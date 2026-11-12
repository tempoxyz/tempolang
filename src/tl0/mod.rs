//! tl0 stage0: the Rust bootstrap compiler for tl0, the systems subset of
//! tempolang that tlc itself is written in (docs/ARCHITECTURE.md, Bootstrap). It parses a
//! tl0 file and emits a static x86-64 Linux ELF executable directly: no
//! assembler, no linker, no libc in the output.
//!
//! Code model: a stack machine on rax. Every scalar value is a u64 (u8 only
//! exists as a storage type in arrays and struct fields). Locals and
//! parameters live in the rbp frame; arrays and structs are globals in one
//! RW segment at DATA_BASE. Arithmetic traps (ud2, SIGILL) on overflow,
//! division by zero, out-of-bounds indexing, a byte store above 255, loop
//! fuel running out and recursion deeper than MAX_DEPTH.

pub mod lex;
pub mod parse;

use std::collections::HashMap;

use parse::{Ex, Func, Item, St, Ty};

/// Where the code segment is mapped (ELF headers first).
pub const TEXT_BASE: u64 = 0x40_0000;
/// Where globals live.
pub const DATA_BASE: u64 = 0x1000_0000;
/// Deepest call nesting before a trap.
pub const MAX_DEPTH: u64 = 10_000;
const HDR: usize = 64 + 2 * 56;
/// The bump arena's size, 16 GiB: one MAP_NORESERVE mapping made on first use
/// (address space only; pages cost memory once touched).
pub const ARENA_SIZE: u64 = 1 << 34;

/// Compile tl0 source to the bytes of an ELF executable.
pub fn compile(src: &str) -> Result<Vec<u8>, String> {
    let items = parse::parse(src)?;
    let mut g = Gen::new(&items)?;
    g.program(&items)?;
    Ok(g.elf())
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct Label(usize);

struct StructDef {
    fields: Vec<(String, Ty, u64)>,
    size: u64,
}

struct Gen {
    code: Vec<u8>,
    labels: Vec<Option<usize>>,
    fixups: Vec<(usize, Label)>,
    consts: HashMap<String, u64>,
    structs: HashMap<String, StructDef>,
    globals: HashMap<String, (u64, Ty)>,
    data: Vec<u8>,
    data_size: u64,
    funcs: HashMap<String, (Label, usize)>,
    locals: Vec<(String, i32)>,
    n_slots: usize,
    max_slots: usize,
    /// Enclosing loops innermost last: (continue target, break target).
    loops: Vec<(Label, Label)>,
    trap: Label,
    ret: Label,
    /// Runtime routines (call targets): arena_alloc, mmap, argv.
    rt_arena: Label,
    rt_mmap: Label,
    rt_argv: Label,
    /// Hidden zeroed words after the globals: arena pointer, arena end, and
    /// the initial stack pointer (argc, argv[0], ...) saved by _start.
    rt_vars: u64,
    /// Whether the program calls arena_alloc, mmap, argc or argv: only then
    /// does _start save rsp and the runtime routines get emitted, so other
    /// programs compile to the same code as before those intrinsics.
    rt_used: bool,
}

const DEPTH_ADDR: u64 = DATA_BASE;

impl Gen {
    fn new(items: &[Item]) -> Result<Gen, String> {
        let mut g = Gen {
            code: Vec::new(),
            labels: Vec::new(),
            fixups: Vec::new(),
            consts: HashMap::new(),
            structs: HashMap::new(),
            globals: HashMap::new(),
            data: vec![0; 8],
            data_size: 8,
            funcs: HashMap::new(),
            locals: Vec::new(),
            n_slots: 0,
            max_slots: 0,
            loops: Vec::new(),
            trap: Label(0),
            ret: Label(0),
            rt_arena: Label(0),
            rt_mmap: Label(0),
            rt_argv: Label(0),
            rt_vars: 0,
            rt_used: items.iter().any(|it| matches!(it, Item::Func(f) if f.body.iter().any(st_uses_runtime))),
        };
        g.trap = g.label();
        g.ret = g.label();
        g.rt_arena = g.label();
        g.rt_mmap = g.label();
        g.rt_argv = g.label();
        for it in items {
            match it {
                Item::Const(n, v) => {
                    if g.consts.insert(n.clone(), *v).is_some() {
                        return Err(format!("const {n} defined twice"));
                    }
                }
                Item::Struct(n, fields) => {
                    let mut off = 0u64;
                    let mut fs = Vec::new();
                    for (f, t) in fields {
                        let sz = g.size(t)?;
                        let al = g.align(t);
                        off = off.next_multiple_of(al);
                        fs.push((f.clone(), t.clone(), off));
                        off += sz;
                    }
                    g.structs.insert(n.clone(), StructDef { fields: fs, size: off.next_multiple_of(8).max(8) });
                }
                Item::Func(f) => {
                    let l = g.label();
                    if g.funcs.insert(f.name.clone(), (l, f.params.len())).is_some() {
                        return Err(format!("line {}: fn {} defined twice", f.line, f.name));
                    }
                }
                Item::Var(..) => {}
            }
        }
        // Initialized globals first, so the file holds only their bytes.
        for pass in 0..2 {
            for it in items {
                if let Item::Var(n, t, init) = it {
                    if init.is_some() != (pass == 0) {
                        continue;
                    }
                    let t = g.resolve(t)?;
                    let sz = g.size(&t)?;
                    let addr = g.data_size.next_multiple_of(8);
                    g.data_size = addr + sz;
                    if let Some(bytes) = init {
                        if bytes.len() as u64 > sz {
                            return Err(format!("var {n}: initializer longer than its {sz} bytes"));
                        }
                        g.data.resize(addr as usize, 0);
                        g.data.extend_from_slice(bytes);
                    }
                    if g.globals.insert(n.clone(), (DATA_BASE + addr, t)).is_some() {
                        return Err(format!("var {n} defined twice"));
                    }
                }
            }
        }
        // Hidden runtime words, zeroed (past every initialized byte).
        if g.rt_used {
            let at = g.data_size.next_multiple_of(8);
            g.rt_vars = DATA_BASE + at;
            g.data_size = at + 24;
        }
        Ok(g)
    }

    /// Replace array lengths named by consts with their values.
    fn resolve(&self, t: &Ty) -> Result<Ty, String> {
        Ok(match t {
            Ty::Arr(e, n) => Ty::Arr(Box::new(self.resolve(e)?), *n),
            Ty::ArrNamed(e, n) => {
                let v = *self.consts.get(n).ok_or(format!("unknown const {n}"))?;
                Ty::Arr(Box::new(self.resolve(e)?), v)
            }
            t => t.clone(),
        })
    }

    fn size(&self, t: &Ty) -> Result<u64, String> {
        Ok(match t {
            Ty::U8 => 1,
            Ty::U64 => 8,
            Ty::Arr(e, n) => self.size(e)?.checked_mul(*n).ok_or("array too large")?,
            Ty::ArrNamed(..) => self.size(&self.resolve(t)?)?,
            Ty::Struct(s) => self.structs.get(s).ok_or(format!("unknown struct {s}"))?.size,
        })
    }

    fn align(&self, t: &Ty) -> u64 {
        match t {
            Ty::U8 => 1,
            Ty::Arr(e, _) | Ty::ArrNamed(e, _) => self.align(e),
            _ => 8,
        }
    }

    // ---- encoding ----

    fn b(&mut self, bytes: &[u8]) {
        self.code.extend_from_slice(bytes);
    }

    fn label(&mut self) -> Label {
        self.labels.push(None);
        Label(self.labels.len() - 1)
    }

    fn bind(&mut self, l: Label) {
        self.labels[l.0] = Some(self.code.len());
    }

    fn rel(&mut self, l: Label) {
        self.fixups.push((self.code.len(), l));
        self.b(&[0; 4]);
    }

    fn jmp(&mut self, l: Label) {
        self.b(&[0xe9]);
        self.rel(l);
    }

    /// jcc with a condition code: 2 b, 3 ae, 4 e, 5 ne, 6 be, 7 a.
    fn jcc(&mut self, cc: u8, l: Label) {
        self.b(&[0x0f, 0x80 | cc]);
        self.rel(l);
    }

    fn mov_rax(&mut self, v: u64) {
        self.b(&[0x48, 0xb8]);
        self.b(&v.to_le_bytes());
    }

    fn mov_rcx(&mut self, v: u64) {
        self.b(&[0x48, 0xb9]);
        self.b(&v.to_le_bytes());
    }

    fn frame_load(&mut self, d: i32) {
        self.b(&[0x48, 0x8b, 0x85]);
        self.b(&d.to_le_bytes());
    }

    fn frame_store(&mut self, d: i32) {
        self.b(&[0x48, 0x89, 0x85]);
        self.b(&d.to_le_bytes());
    }

    // ---- program ----

    fn program(&mut self, items: &[Item]) -> Result<(), String> {
        let main = self.funcs.get("main").ok_or("no fn main")?.0;
        // _start: save the initial rsp (argc, argv...); rax = main(); exit(rax).
        if self.rt_used {
            self.mov_rcx(self.rt_vars + 16);
            self.b(&[0x48, 0x89, 0x21]); // mov [rcx], rsp
        }
        self.b(&[0xe8]);
        self.rel(main);
        self.b(&[0x48, 0x89, 0xc7]); // mov rdi, rax
        self.mov_rax(60);
        self.b(&[0x0f, 0x05]);
        let trap = self.trap;
        self.bind(trap);
        self.b(&[0x0f, 0x0b]);
        if self.rt_used {
            self.runtime();
        }
        for it in items {
            if let Item::Func(f) = it {
                self.func(f)?;
            }
        }
        for &(at, l) in &self.fixups {
            let t = self.labels[l.0].expect("bound label");
            let rel = (t as i64 - (at as i64 + 4)) as i32;
            self.code[at..at + 4].copy_from_slice(&rel.to_le_bytes());
        }
        Ok(())
    }

    /// Shared routines the intrinsics call. They clobber rcx, rdx, rsi, rdi
    /// and r8-r11, which the stack machine never holds values in.
    fn runtime(&mut self) {
        let trap = self.trap;
        // mmap: rax = len -> rax = address of a fresh zeroed private mapping.
        let l = self.rt_mmap;
        self.bind(l);
        self.b(&[0x48, 0x89, 0xc6, 0x31, 0xff]); // mov rsi, rax; xor edi, edi
        self.b(&[0xba, 3, 0, 0, 0]); // mov edx, PROT_READ|PROT_WRITE
        self.b(&[0x41, 0xba, 0x22, 0x40, 0, 0]); // mov r10d, MAP_PRIVATE|MAP_ANONYMOUS|MAP_NORESERVE
        self.b(&[0x49, 0xc7, 0xc0, 0xff, 0xff, 0xff, 0xff]); // mov r8, -1
        self.b(&[0x45, 0x31, 0xc9, 0xb8, 9, 0, 0, 0, 0x0f, 0x05]); // xor r9d, r9d; mov eax, 9; syscall
        self.b(&[0x48, 0x3d, 0x00, 0xf0, 0xff, 0xff]); // cmp rax, -4096
        self.jcc(7, trap);
        self.b(&[0xc3]);
        // arena_alloc: rax = bytes -> rax = address of zeroed, 8-aligned memory.
        let (l, have) = (self.rt_arena, self.label());
        self.bind(l);
        self.b(&[0x48, 0x83, 0xc0, 0x07]); // add rax, 7
        self.jcc(2, trap);
        self.b(&[0x48, 0x83, 0xe0, 0xf8, 0x48, 0x89, 0xc2]); // and rax, -8; mov rdx, rax
        self.mov_rcx(self.rt_vars);
        self.b(&[0x48, 0x8b, 0x01, 0x48, 0x85, 0xc0]); // mov rax, [rcx]; test rax, rax
        self.jcc(5, have);
        self.b(&[0x52]); // push rdx
        self.mov_rax(ARENA_SIZE);
        self.b(&[0xe8]);
        let m = self.rt_mmap;
        self.rel(m);
        self.b(&[0x5a]); // pop rdx
        self.mov_rcx(self.rt_vars);
        self.b(&[0x48, 0x89, 0x01]); // mov [rcx], rax
        self.mov_rcx(ARENA_SIZE);
        self.b(&[0x48, 0x8d, 0x34, 0x08]); // lea rsi, [rax + rcx]
        self.mov_rcx(self.rt_vars);
        self.b(&[0x48, 0x89, 0x71, 0x08]); // mov [rcx + 8], rsi
        self.bind(have);
        self.b(&[0x48, 0x89, 0xc6, 0x48, 0x01, 0xd6]); // mov rsi, rax; add rsi, rdx
        self.jcc(2, trap);
        self.b(&[0x48, 0x3b, 0x71, 0x08]); // cmp rsi, [rcx + 8]
        self.jcc(7, trap);
        self.b(&[0x48, 0x89, 0x31, 0xc3]); // mov [rcx], rsi; ret
        // argv: rdi = i, rsi = destination, rdx = cap -> rax = bytes copied.
        let (l, top, done) = (self.rt_argv, self.label(), self.label());
        self.bind(l);
        self.mov_rcx(self.rt_vars + 16);
        self.b(&[0x48, 0x8b, 0x09, 0x48, 0x8b, 0x01]); // mov rcx, [rcx]; mov rax, [rcx]
        self.b(&[0x48, 0x39, 0xc7]); // cmp rdi, rax
        self.jcc(3, trap);
        self.b(&[0x4c, 0x8b, 0x44, 0xf9, 0x08, 0x31, 0xc0]); // mov r8, [rcx + rdi*8 + 8]; xor eax, eax
        self.bind(top);
        self.b(&[0x45, 0x0f, 0xb6, 0x0c, 0x00, 0x45, 0x85, 0xc9]); // movzx r9d, byte [r8 + rax]; test r9d, r9d
        self.jcc(4, done);
        self.b(&[0x48, 0x39, 0xd0]); // cmp rax, rdx
        self.jcc(3, trap);
        self.b(&[0x44, 0x88, 0x0c, 0x06, 0x48, 0x83, 0xc0, 0x01]); // mov [rsi + rax], r9b; add rax, 1
        self.jmp(top);
        self.bind(done);
        self.b(&[0xc3]);
    }

    /// rax = a, rcx = b for a two-argument intrinsic.
    fn args2(&mut self, n: &str, args: &[Ex]) -> Result<(), String> {
        if args.len() != 2 {
            return Err(format!("{n} takes 2 arguments"));
        }
        self.expr(&args[0])?;
        self.b(&[0x50]);
        self.expr(&args[1])?;
        self.b(&[0x48, 0x89, 0xc1, 0x58]); // mov rcx, rax; pop rax
        Ok(())
    }

    /// rax = the single argument of an intrinsic.
    fn args1(&mut self, n: &str, args: &[Ex]) -> Result<(), String> {
        if args.len() != 1 {
            return Err(format!("{n} takes 1 argument"));
        }
        self.expr(&args[0])
    }

    /// A global [u8; N] named by a buffer argument: (address, N).
    fn byte_buf(&self, n: &str, e: &Ex) -> Result<(u64, u64), String> {
        let Ex::Name(buf) = e else { return Err(format!("{n}: buf must name a global [u8; N]")) };
        let (addr, t) = self.globals.get(buf).cloned().ok_or(format!("unknown buffer {buf}"))?;
        match t {
            Ty::Arr(e, len) if *e == Ty::U8 => Ok((addr, len)),
            _ => Err(format!("{buf} is not a byte array")),
        }
    }

    fn func(&mut self, f: &Func) -> Result<(), String> {
        let (entry, _) = self.funcs[&f.name];
        self.bind(entry);
        self.ret = self.label();
        self.b(&[0x55, 0x48, 0x89, 0xe5]); // push rbp; mov rbp, rsp
        self.b(&[0x48, 0x81, 0xec]); // sub rsp, imm32
        let frame_at = self.code.len();
        self.b(&[0; 4]);
        // Depth guard: ++depth > MAX_DEPTH traps.
        self.mov_rcx(DEPTH_ADDR);
        self.b(&[0x48, 0x8b, 0x11, 0x48, 0x83, 0xc2, 0x01, 0x48, 0x89, 0x11]);
        self.mov_rax(MAX_DEPTH);
        self.b(&[0x48, 0x39, 0xc2]); // cmp rdx, rax
        let trap = self.trap;
        self.jcc(7, trap);
        self.locals.clear();
        let n = f.params.len() as i32;
        for (i, p) in f.params.iter().enumerate() {
            self.locals.push((p.clone(), 16 + 8 * (n - 1 - i as i32)));
        }
        self.n_slots = 0;
        self.max_slots = 0;
        self.block(&f.body)?;
        self.mov_rax(0);
        let ret = self.ret;
        self.bind(ret);
        // --depth; leave; ret (rax holds the result).
        self.mov_rcx(DEPTH_ADDR);
        self.b(&[0x48, 0x8b, 0x11, 0x48, 0x83, 0xea, 0x01, 0x48, 0x89, 0x11]);
        self.b(&[0x48, 0x89, 0xec, 0x5d, 0xc3]);
        let frame = (8 * self.max_slots as i32 + 15) & !15;
        self.code[frame_at..frame_at + 4].copy_from_slice(&frame.to_le_bytes());
        Ok(())
    }

    fn block(&mut self, list: &[St]) -> Result<(), String> {
        let (nl, ns) = (self.locals.len(), self.n_slots);
        for s in list {
            self.stmt(s)?;
        }
        self.locals.truncate(nl);
        self.n_slots = ns;
        Ok(())
    }

    fn slot(&mut self) -> i32 {
        self.n_slots += 1;
        self.max_slots = self.max_slots.max(self.n_slots);
        -8 * self.n_slots as i32
    }

    fn stmt(&mut self, s: &St) -> Result<(), String> {
        match s {
            St::Let(n, e) => {
                self.expr(e)?;
                let d = self.slot();
                self.frame_store(d);
                self.locals.push((n.clone(), d));
            }
            St::Assign(lv, e) => {
                if let Ex::Name(n) = lv
                    && let Some(d) = self.local(n)
                {
                    self.expr(e)?;
                    self.frame_store(d);
                    return Ok(());
                }
                let t = self.place(lv)?;
                self.b(&[0x50]); // push rax
                self.expr(e)?;
                self.b(&[0x59]); // pop rcx
                match t {
                    Ty::U64 => self.b(&[0x48, 0x89, 0x01]),
                    Ty::U8 => {
                        self.b(&[0x48, 0x3d, 0xff, 0, 0, 0]); // cmp rax, 255
                        let trap = self.trap;
                        self.jcc(7, trap);
                        self.b(&[0x88, 0x01]);
                    }
                    _ => return Err("only u64 and u8 places can be assigned".into()),
                }
            }
            St::Expr(e) => self.expr(e)?,
            St::If(c, t, e) => {
                let (f, end) = (self.label(), self.label());
                self.expr(c)?;
                self.b(&[0x48, 0x85, 0xc0]);
                self.jcc(4, f);
                self.block(t)?;
                self.jmp(end);
                self.bind(f);
                self.block(e)?;
                self.bind(end);
            }
            St::While(c, fuel, body) => {
                // A hidden fuel counter: the loop body may run at most fuel times.
                let fuel = match fuel {
                    Ex::Num(v) => *v,
                    Ex::Name(n) => *self.consts.get(n).ok_or(format!("fuel {n} is not a const"))?,
                    _ => return Err("fuel must be a number or a const".into()),
                };
                let fd = self.slot();
                self.mov_rax(fuel);
                self.frame_store(fd);
                let (head, end) = (self.label(), self.label());
                self.bind(head);
                self.expr(c)?;
                self.b(&[0x48, 0x85, 0xc0]);
                self.jcc(4, end);
                self.frame_load(fd);
                self.b(&[0x48, 0x85, 0xc0]);
                let trap = self.trap;
                self.jcc(4, trap);
                self.b(&[0x48, 0x83, 0xe8, 0x01]); // sub rax, 1
                self.frame_store(fd);
                self.loops.push((head, end));
                self.block(body)?;
                self.loops.pop();
                self.jmp(head);
                self.bind(end);
                self.n_slots -= 1;
            }
            St::Return(e) => {
                match e {
                    Some(e) => self.expr(e)?,
                    None => self.mov_rax(0),
                }
                let ret = self.ret;
                self.jmp(ret);
            }
            St::Break => {
                let (_, end) = *self.loops.last().ok_or("break outside a loop")?;
                self.jmp(end);
            }
            St::Continue => {
                // Back to the condition; the next iteration is charged fuel as usual.
                let (head, _) = *self.loops.last().ok_or("continue outside a loop")?;
                self.jmp(head);
            }
        }
        Ok(())
    }

    fn local(&self, n: &str) -> Option<i32> {
        self.locals.iter().rev().find(|(m, _)| m == n).map(|(_, d)| *d)
    }

    /// rax = the address of a global place; returns its type.
    fn place(&mut self, e: &Ex) -> Result<Ty, String> {
        match e {
            Ex::Name(n) => {
                let (addr, t) = self.globals.get(n).cloned().ok_or(format!("unknown variable {n}"))?;
                self.mov_rax(addr);
                Ok(t)
            }
            Ex::Index(base, i) => {
                let t = self.place(base)?;
                let Ty::Arr(elem, len) = t else { return Err("indexing a non-array".into()) };
                let sz = self.size(&elem)?;
                self.b(&[0x50]);
                self.expr(i)?;
                self.mov_rcx(len);
                self.b(&[0x48, 0x39, 0xc8]); // cmp rax, rcx
                let trap = self.trap;
                self.jcc(3, trap);
                self.b(&[0x48, 0x69, 0xc0]); // imul rax, rax, imm32
                self.b(&(sz as u32).to_le_bytes());
                self.b(&[0x59, 0x48, 0x01, 0xc8]); // pop rcx; add rax, rcx
                Ok(*elem)
            }
            Ex::Field(base, f) => {
                let t = self.place(base)?;
                let Ty::Struct(s) = t else { return Err(format!("field .{f} of a non-struct")) };
                let def = &self.structs[&s];
                let (_, ft, off) =
                    def.fields.iter().find(|(n, _, _)| n == f).cloned().ok_or(format!("no field {f} in {s}"))?;
                self.mov_rcx(off);
                self.b(&[0x48, 0x01, 0xc8]);
                Ok(ft)
            }
            _ => Err("not a place".into()),
        }
    }

    fn expr(&mut self, e: &Ex) -> Result<(), String> {
        match e {
            Ex::Num(v) => self.mov_rax(*v),
            Ex::Name(n) if self.local(n).is_some() => {
                let d = self.local(n).unwrap();
                self.frame_load(d);
            }
            Ex::Name(n) if self.consts.contains_key(n) => self.mov_rax(self.consts[n]),
            Ex::Name(_) | Ex::Index(..) | Ex::Field(..) => match self.place(e)? {
                Ty::U64 => self.b(&[0x48, 0x8b, 0x00]),
                Ty::U8 => self.b(&[0x0f, 0xb6, 0x00]),
                _ => return Err("an array or struct is not a value".into()),
            },
            Ex::Not(a) => {
                self.expr(a)?;
                self.b(&[0x48, 0x85, 0xc0, 0x0f, 0x94, 0xc0, 0x0f, 0xb6, 0xc0]);
            }
            Ex::Call(n, args) => return self.call(n, args),
            Ex::Bin(op, a, b) if *op == "&&" || *op == "||" => {
                let (short, end) = (self.label(), self.label());
                self.expr(a)?;
                self.b(&[0x48, 0x85, 0xc0]);
                self.jcc(if *op == "&&" { 4 } else { 5 }, short);
                self.expr(b)?;
                self.b(&[0x48, 0x85, 0xc0, 0x0f, 0x95, 0xc0, 0x0f, 0xb6, 0xc0]);
                self.jmp(end);
                self.bind(short);
                self.mov_rax(if *op == "&&" { 0 } else { 1 });
                self.bind(end);
            }
            Ex::Bin(op, a, b) => {
                self.expr(a)?;
                self.b(&[0x50]);
                self.expr(b)?;
                self.b(&[0x48, 0x89, 0xc1, 0x58]); // mov rcx, rax; pop rax
                let trap = self.trap;
                match *op {
                    "+" => {
                        self.b(&[0x48, 0x01, 0xc8]);
                        self.jcc(2, trap);
                    }
                    "-" => {
                        self.b(&[0x48, 0x29, 0xc8]);
                        self.jcc(2, trap);
                    }
                    "*" => {
                        self.b(&[0x48, 0xf7, 0xe1]);
                        self.jcc(2, trap);
                    }
                    "/" | "%" => {
                        self.b(&[0x48, 0x85, 0xc9]);
                        self.jcc(4, trap);
                        self.b(&[0x31, 0xd2, 0x48, 0xf7, 0xf1]);
                        if *op == "%" {
                            self.b(&[0x48, 0x89, 0xd0]);
                        }
                    }
                    "&" => self.b(&[0x48, 0x21, 0xc8]),
                    "|" => self.b(&[0x48, 0x09, 0xc8]),
                    "^" => self.b(&[0x48, 0x31, 0xc8]),
                    "<<" | ">>" => {
                        self.b(&[0x48, 0x83, 0xf9, 0x3f]); // cmp rcx, 63
                        self.jcc(7, trap);
                        self.b(&[0x48, 0xd3, if *op == "<<" { 0xe0 } else { 0xe8 }]);
                    }
                    cmp => {
                        let cc = match cmp {
                            "==" => 0x94,
                            "!=" => 0x95,
                            "<" => 0x92,
                            "<=" => 0x96,
                            ">" => 0x97,
                            ">=" => 0x93,
                            _ => return Err(format!("unknown operator {cmp}")),
                        };
                        self.b(&[0x48, 0x39, 0xc8, 0x0f, cc, 0xc0, 0x0f, 0xb6, 0xc0]);
                    }
                }
            }
        }
        Ok(())
    }

    fn call(&mut self, n: &str, args: &[Ex]) -> Result<(), String> {
        let trap = self.trap;
        match n {
            "exit" => {
                if args.len() != 1 {
                    return Err("exit takes 1 argument".into());
                }
                self.expr(&args[0])?;
                self.b(&[0x48, 0x89, 0xc7]);
                self.mov_rax(60);
                self.b(&[0x0f, 0x05]);
                return Ok(());
            }
            "read" | "write" => {
                // read/write(fd, buf, off, len): buf a global [u8; N];
                // off + len <= N is checked.
                if args.len() != 4 {
                    return Err(format!("{n} takes (fd, buf, off, len)"));
                }
                let (addr, len) = self.byte_buf(n, &args[1])?;
                for a in [&args[0], &args[2], &args[3]] {
                    self.expr(a)?;
                    self.b(&[0x50]);
                }
                self.b(&[0x5a, 0x5e, 0x5f]); // pop rdx; pop rsi; pop rdi
                self.b(&[0x48, 0x89, 0xf0, 0x48, 0x01, 0xd0]); // mov rax, rsi; add rax, rdx
                self.jcc(2, trap);
                self.mov_rcx(len);
                self.b(&[0x48, 0x39, 0xc8]);
                self.jcc(7, trap);
                self.mov_rax(addr);
                self.b(&[0x48, 0x01, 0xc6]); // add rsi, rax
                self.mov_rax(if n == "read" { 0 } else { 1 });
                self.b(&[0x0f, 0x05]);
                return Ok(());
            }
            "wadd" | "wsub" | "wmul" | "sar" | "slt" => {
                self.args2(n, args)?;
                match n {
                    "wadd" => self.b(&[0x48, 0x01, 0xc8]),
                    "wsub" => self.b(&[0x48, 0x29, 0xc8]),
                    "wmul" => self.b(&[0x48, 0x0f, 0xaf, 0xc1]), // imul rax, rcx
                    "sar" => {
                        self.b(&[0x48, 0x83, 0xf9, 0x3f]); // cmp rcx, 63
                        self.jcc(7, trap);
                        self.b(&[0x48, 0xd3, 0xf8]); // sar rax, cl
                    }
                    _ => self.b(&[0x48, 0x39, 0xc8, 0x0f, 0x9c, 0xc0, 0x0f, 0xb6, 0xc0]), // setl
                }
                return Ok(());
            }
            "neg" => {
                self.args1(n, args)?;
                self.b(&[0x48, 0xf7, 0xd8]);
                return Ok(());
            }
            "arena_alloc" | "mmap" => {
                self.args1(n, args)?;
                self.b(&[0xe8]);
                let l = if n == "mmap" { self.rt_mmap } else { self.rt_arena };
                self.rel(l);
                return Ok(());
            }
            "load64" | "load8" => {
                self.args1(n, args)?;
                self.b(if n == "load64" { &[0x48, 0x8b, 0x00] } else { &[0x0f, 0xb6, 0x00] });
                return Ok(());
            }
            "store64" | "store8" => {
                // store64/store8(addr, v): rax = v afterwards.
                self.args2(n, args)?;
                self.b(&[0x48, 0x91]); // xchg rax, rcx: rcx = addr, rax = v
                if n == "store64" {
                    self.b(&[0x48, 0x89, 0x01]);
                } else {
                    self.b(&[0x48, 0x3d, 0xff, 0, 0, 0]);
                    self.jcc(7, trap);
                    self.b(&[0x88, 0x01]);
                }
                return Ok(());
            }
            "mprotect" => {
                // mprotect(addr, len, prot) -> 0; traps on a negative return.
                if args.len() != 3 {
                    return Err("mprotect takes (addr, len, prot)".into());
                }
                for a in args {
                    self.expr(a)?;
                    self.b(&[0x50]);
                }
                self.b(&[0x5a, 0x5e, 0x5f]); // pop rdx; pop rsi; pop rdi
                self.b(&[0xb8, 10, 0, 0, 0, 0x0f, 0x05]); // mov eax, 10; syscall
                self.b(&[0x48, 0x85, 0xc0]); // test rax, rax
                self.jcc(8, trap); // js
                return Ok(());
            }
            "call2" => {
                // call2(f, a, b): a SysV call of code address f with rdi = a,
                // rsi = b and rsp 16-aligned; rax = its result. The stack
                // machine keeps nothing live in registers but rbp/rsp, which
                // the callee preserves.
                if args.len() != 3 {
                    return Err("call2 takes (f, a, b)".into());
                }
                for a in args {
                    self.expr(a)?;
                    self.b(&[0x50]);
                }
                self.b(&[0x5e, 0x5f, 0x58]); // pop rsi; pop rdi; pop rax
                self.b(&[0x48, 0x89, 0xe2, 0x48, 0x83, 0xe4, 0xf0]); // mov rdx, rsp; and rsp, -16
                self.b(&[0x52, 0x52, 0xff, 0xd0, 0x5c]); // push rdx; push rdx; call rax; pop rsp
                return Ok(());
            }
            "syscall6" => {
                // syscall6(nr, a, b, c, d, e, f): the raw Linux syscall nr with
                // rdi, rsi, rdx, r10, r8, r9 = a..f; rax = its raw result
                // (a negative errno as a wrapped u64). open, close, fork,
                // execve, pipe2, dup2 and wait4 are this plus arena memory.
                if args.len() != 7 {
                    return Err("syscall6 takes (nr, a, b, c, d, e, f)".into());
                }
                for a in args {
                    self.expr(a)?;
                    self.b(&[0x50]);
                }
                // pop r9; pop r8; pop r10; pop rdx; pop rsi; pop rdi; pop rax; syscall
                self.b(&[0x41, 0x59, 0x41, 0x58, 0x41, 0x5a, 0x5a, 0x5e, 0x5f, 0x58, 0x0f, 0x05]);
                return Ok(());
            }
            "bufaddr" => {
                // bufaddr(buf): the address of a global [u8; N], for syscall6.
                if args.len() != 1 {
                    return Err("bufaddr takes (buf)".into());
                }
                let (addr, _) = self.byte_buf(n, &args[0])?;
                self.mov_rax(addr);
                return Ok(());
            }
            "argc" => {
                if !args.is_empty() {
                    return Err("argc takes no arguments".into());
                }
                self.mov_rcx(self.rt_vars + 16);
                self.b(&[0x48, 0x8b, 0x01, 0x48, 0x8b, 0x00]); // mov rax, [rcx]; mov rax, [rax]
                return Ok(());
            }
            "argv" => {
                // argv(i, buf, off, cap): copy argument i into buf[off..];
                // off + cap <= N is checked, and an argument longer than cap traps.
                if args.len() != 4 {
                    return Err("argv takes (i, buf, off, cap)".into());
                }
                let (addr, len) = self.byte_buf(n, &args[1])?;
                for a in [&args[0], &args[2], &args[3]] {
                    self.expr(a)?;
                    self.b(&[0x50]);
                }
                self.b(&[0x5a, 0x5e, 0x5f]); // pop rdx; pop rsi; pop rdi
                self.b(&[0x48, 0x89, 0xf0, 0x48, 0x01, 0xd0]); // mov rax, rsi; add rax, rdx
                self.jcc(2, trap);
                self.mov_rcx(len);
                self.b(&[0x48, 0x39, 0xc8]);
                self.jcc(7, trap);
                self.mov_rax(addr);
                self.b(&[0x48, 0x01, 0xc6, 0xe8]); // add rsi, rax; call
                let l = self.rt_argv;
                self.rel(l);
                return Ok(());
            }
            _ => {}
        }
        let (l, np) = *self.funcs.get(n).ok_or(format!("unknown function {n}"))?;
        if np != args.len() {
            return Err(format!("{n} takes {np} argument(s), got {}", args.len()));
        }
        for a in args {
            self.expr(a)?;
            self.b(&[0x50]);
        }
        self.b(&[0xe8]);
        self.rel(l);
        if np > 0 {
            self.b(&[0x48, 0x81, 0xc4]);
            self.b(&(8 * np as u32).to_le_bytes());
        }
        Ok(())
    }

    /// The executable: ELF header, a R+X segment for headers and code, and a
    /// RW segment at DATA_BASE (initialized bytes from the file, the rest zero).
    fn elf(&self) -> Vec<u8> {
        let code_end = HDR + self.code.len();
        let data_off = code_end.next_multiple_of(4096);
        let mut f = Vec::with_capacity(data_off + self.data.len());
        let entry = TEXT_BASE + HDR as u64;
        f.extend_from_slice(&[0x7f, b'E', b'L', b'F', 2, 1, 1, 0]);
        f.extend_from_slice(&[0; 8]);
        f.extend_from_slice(&2u16.to_le_bytes()); // ET_EXEC
        f.extend_from_slice(&62u16.to_le_bytes()); // EM_X86_64
        f.extend_from_slice(&1u32.to_le_bytes());
        f.extend_from_slice(&entry.to_le_bytes());
        f.extend_from_slice(&64u64.to_le_bytes()); // phoff
        f.extend_from_slice(&0u64.to_le_bytes()); // shoff
        f.extend_from_slice(&0u32.to_le_bytes());
        f.extend_from_slice(&64u16.to_le_bytes()); // ehsize
        f.extend_from_slice(&56u16.to_le_bytes()); // phentsize
        f.extend_from_slice(&2u16.to_le_bytes()); // phnum
        f.extend_from_slice(&[0; 6]); // shentsize, shnum, shstrndx
        let ph = |f: &mut Vec<u8>, flags: u32, off: u64, vaddr: u64, filesz: u64, memsz: u64| {
            f.extend_from_slice(&1u32.to_le_bytes()); // PT_LOAD
            f.extend_from_slice(&flags.to_le_bytes());
            f.extend_from_slice(&off.to_le_bytes());
            f.extend_from_slice(&vaddr.to_le_bytes());
            f.extend_from_slice(&vaddr.to_le_bytes());
            f.extend_from_slice(&filesz.to_le_bytes());
            f.extend_from_slice(&memsz.to_le_bytes());
            f.extend_from_slice(&4096u64.to_le_bytes());
        };
        ph(&mut f, 5, 0, TEXT_BASE, code_end as u64, code_end as u64);
        let filesz = self.data.len() as u64;
        ph(&mut f, 6, data_off as u64, DATA_BASE, filesz, self.data_size.max(filesz).next_multiple_of(8));
        f.extend_from_slice(&self.code);
        f.resize(data_off, 0);
        f.extend_from_slice(&self.data);
        f
    }
}

const RUNTIME_INTRINSICS: [&str; 4] = ["arena_alloc", "mmap", "argc", "argv"];

fn st_uses_runtime(s: &St) -> bool {
    match s {
        St::Let(_, e) | St::Expr(e) | St::Return(Some(e)) => ex_uses_runtime(e),
        St::Assign(a, b) => ex_uses_runtime(a) || ex_uses_runtime(b),
        St::If(c, t, e) => ex_uses_runtime(c) || t.iter().any(st_uses_runtime) || e.iter().any(st_uses_runtime),
        St::While(c, f, b) => ex_uses_runtime(c) || ex_uses_runtime(f) || b.iter().any(st_uses_runtime),
        St::Return(None) | St::Break | St::Continue => false,
    }
}

fn ex_uses_runtime(e: &Ex) -> bool {
    match e {
        Ex::Num(_) | Ex::Name(_) => false,
        Ex::Call(n, args) => RUNTIME_INTRINSICS.contains(&n.as_str()) || args.iter().any(ex_uses_runtime),
        Ex::Index(a, b) | Ex::Bin(_, a, b) => ex_uses_runtime(a) || ex_uses_runtime(b),
        Ex::Field(a, _) | Ex::Not(a) => ex_uses_runtime(a),
    }
}

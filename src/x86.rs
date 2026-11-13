//! Native x86-64 backend: tlc emits machine code bytes itself (no assembler,
//! no LLVM, no libc).
//!
//! Each operation becomes one function with the SysV ABI:
//!
//!   extern "sysv64" fn(cells: *const *mut U256, args: *const U256) -> u64
//!
//! - cells: one pointer per slot of the operation (OpCode::slots), each to a
//!   32-byte little-endian u256 cell. A slot is a scalar, or a map entry named
//!   by its address parameters (balance[from], balance[to] are two slots).
//!   The caller resolves slots to pointers for the call's arguments; when two
//!   keys are the same address (from == to) both slots get the same pointer.
//!   The code reads and writes cells through the pointers at the point the
//!   source does, never caching a cell across statements, so aliasing behaves
//!   exactly like the interpreter.
//! - args: the parameters, 32 bytes each, little-endian (addresses too).
//! - returns 0 on success, or k: the 1-based index of the failing require's
//!   error in Program::errors().
//!
//! Additions are add/adc chains and subtractions sub/sbb chains, with a jc to
//! a ud2 trap: the checker proved they cannot overflow, so a trap means the
//! proof or this compiler is wrong. Comparisons are limb-wise: a sub/sbb
//! chain sets the carry for < and >, an xor/or chain the zero flag for == and
//! !=. Conjunctions short-circuit. A require jumps to an out-of-line block
//! that returns its error code. Only compile programs the checker accepted:
//! the code relies on its checks-before-effects rule for atomic reverts
//! (compile re-checks that rule syntactically and refuses otherwise).

use crate::ast::*;
use crate::num::U256;

pub const RAX: u8 = 0;
pub const RCX: u8 = 1;
pub const RDX: u8 = 2;
pub const RSP: u8 = 4;
pub const RBP: u8 = 5;
pub const RSI: u8 = 6;
pub const RDI: u8 = 7;
pub const R8: u8 = 8;
pub const R9: u8 = 9;
pub const R10: u8 = 10;
pub const R11: u8 = 11;

/// Condition codes for jcc.
const CC_B: u8 = 0x2; // carry
const CC_AE: u8 = 0x3; // no carry
const CC_E: u8 = 0x4; // zero
const CC_NE: u8 = 0x5; // not zero

/// ALU opcodes, r/m64 <- r/m64 op r64.
const ADD: u8 = 0x01;
const ADC: u8 = 0x11;
const SUB: u8 = 0x29;
const SBB: u8 = 0x19;
const XOR: u8 = 0x31;
const OR: u8 = 0x09;

/// Most slots an operation may have.
pub const MAX_SLOTS: usize = 64;

/// A cell an operation reads or writes.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Slot {
    Scalar(u8),
    Map(MapRef),
}

#[derive(Clone, Debug)]
pub struct OpCode {
    pub name: String,
    /// Offset of the function's entry in Compiled::code.
    pub offset: usize,
    pub len: usize,
    pub n_params: usize,
    /// cells[i] points at slots[i].
    pub slots: Vec<Slot>,
}

#[derive(Clone, Debug)]
pub struct Compiled {
    pub code: Vec<u8>,
    pub ops: Vec<OpCode>,
    /// Return code k means errors[k - 1].
    pub errors: Vec<String>,
}

impl Compiled {
    pub fn error_name(&self, k: u64) -> Option<&str> {
        if k == 0 {
            return None;
        }
        self.errors.get(k as usize - 1).map(|s| s.as_str())
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Label(usize);

/// A tiny x86-64 encoder: the few instructions the backend needs.
#[derive(Default)]
pub struct Asm {
    pub code: Vec<u8>,
    labels: Vec<Option<usize>>,
    fixups: Vec<(usize, Label)>,
}

impl Asm {
    fn byte(&mut self, b: u8) {
        self.code.push(b);
    }

    fn bytes(&mut self, b: &[u8]) {
        self.code.extend_from_slice(b);
    }

    fn i32(&mut self, v: i32) {
        self.bytes(&v.to_le_bytes());
    }

    pub fn label(&mut self) -> Label {
        self.labels.push(None);
        Label(self.labels.len() - 1)
    }

    pub fn bind(&mut self, l: Label) {
        assert!(self.labels[l.0].is_none(), "label bound twice");
        self.labels[l.0] = Some(self.code.len());
    }

    fn rex(&mut self, w: bool, reg: u8, base: u8) {
        let v = 0x40 | ((w as u8) << 3) | (((reg >> 3) & 1) << 2) | ((base >> 3) & 1);
        if v != 0x40 {
            self.byte(v);
        }
    }

    /// ModRM for [base + disp], without SIB (base is never rsp or r12).
    fn mem(&mut self, reg: u8, base: u8, disp: i32) {
        assert!(base & 7 != RSP, "rsp/r12 bases need a SIB byte");
        let (r, b) = ((reg & 7) << 3, base & 7);
        if disp == 0 && b != RBP {
            self.byte(r | b);
        } else if (-128..=127).contains(&disp) {
            self.byte(0x40 | r | b);
            self.byte(disp as i8 as u8);
        } else {
            self.byte(0x80 | r | b);
            self.i32(disp);
        }
    }

    /// mov dst, [base + disp]
    pub fn load(&mut self, dst: u8, base: u8, disp: i32) {
        self.rex(true, dst, base);
        self.byte(0x8b);
        self.mem(dst, base, disp);
    }

    /// mov [base + disp], src
    pub fn store(&mut self, base: u8, disp: i32, src: u8) {
        self.rex(true, src, base);
        self.byte(0x89);
        self.mem(src, base, disp);
    }

    /// op dst, src (64-bit register to register).
    pub fn alu(&mut self, opcode: u8, dst: u8, src: u8) {
        self.rex(true, src, dst);
        self.byte(opcode);
        self.byte(0xc0 | ((src & 7) << 3) | (dst & 7));
    }

    /// mov dst, imm: mov r32, imm32 (zero-extends) when it fits, else movabs.
    /// Neither form touches the flags, so it can sit inside an adc chain.
    pub fn mov_imm(&mut self, dst: u8, v: u64) {
        if v <= u32::MAX as u64 {
            self.rex(false, 0, dst);
            self.byte(0xb8 + (dst & 7));
            self.bytes(&(v as u32).to_le_bytes());
        } else {
            self.rex(true, 0, dst);
            self.byte(0xb8 + (dst & 7));
            self.bytes(&v.to_le_bytes());
        }
    }

    fn rel32(&mut self, l: Label) {
        self.fixups.push((self.code.len(), l));
        self.i32(0);
    }

    pub fn jcc(&mut self, cc: u8, l: Label) {
        self.bytes(&[0x0f, 0x80 | cc]);
        self.rel32(l);
    }

    pub fn jmp(&mut self, l: Label) {
        self.byte(0xe9);
        self.rel32(l);
    }

    pub fn push_rbp(&mut self) {
        self.byte(0x55);
    }

    pub fn mov_rbp_rsp(&mut self) {
        self.bytes(&[0x48, 0x89, 0xe5]);
    }

    /// sub rsp, imm32; returns the immediate's position for patching.
    pub fn sub_rsp(&mut self) -> usize {
        self.bytes(&[0x48, 0x81, 0xec]);
        let at = self.code.len();
        self.i32(0);
        at
    }

    pub fn patch_i32(&mut self, at: usize, v: i32) {
        self.code[at..at + 4].copy_from_slice(&v.to_le_bytes());
    }

    pub fn xor_eax_eax(&mut self) {
        self.bytes(&[0x31, 0xc0]);
    }

    pub fn leave_ret(&mut self) {
        self.bytes(&[0xc9, 0xc3]);
    }

    pub fn ud2(&mut self) {
        self.bytes(&[0x0f, 0x0b]);
    }

    pub fn align(&mut self, n: usize) {
        while !self.code.len().is_multiple_of(n) {
            self.byte(0xcc);
        }
    }

    /// Resolve every jump.
    pub fn finish(mut self) -> Vec<u8> {
        for &(at, l) in &self.fixups {
            let target = self.labels[l.0].expect("unbound label");
            let rel = target as i64 - (at as i64 + 4);
            let rel = i32::try_from(rel).expect("jump within 2 GiB");
            self.code[at..at + 4].copy_from_slice(&rel.to_le_bytes());
        }
        self.code
    }
}

/// An operand: a 4-limb value in the frame, an argument, a cell (through
/// its pointer) or an immediate.
#[derive(Clone, Copy, Debug)]
enum Opnd {
    Frame(i32),
    Arg(u8),
    Cell(u8),
    Imm(U256),
}

/// Result limbs, low to high.
const RES: [u8; 4] = [RAX, RCX, R10, R11];
/// Pointer to the left operand's (or destination) cell.
const LPTR: u8 = R9;
/// Pointer to the right operand's cell.
const RPTR: u8 = RDX;
/// The right operand's current limb.
const SCR: u8 = R8;

struct Gen<'a> {
    prog: &'a Program,
    asm: &'a mut Asm,
    errors: &'a [String],
    slots: Vec<Slot>,
    n_locals: usize,
    temps: usize,
    max_temps: usize,
    trap: Label,
    reverts: Vec<(Label, u32)>,
}

impl Gen<'_> {
    fn slot(&self, s: Slot) -> u8 {
        self.slots.iter().position(|x| *x == s).expect("slot collected") as u8
    }

    fn local(&self, l: u8) -> Opnd {
        Opnd::Frame(-32 * (l as i32 + 1))
    }

    fn temp(&mut self) -> Opnd {
        let t = self.temps;
        self.temps += 1;
        self.max_temps = self.max_temps.max(self.temps);
        Opnd::Frame(-32 * ((self.n_locals + t) as i32 + 1))
    }

    /// Load a cell operand's pointer into ptr.
    fn prep(&mut self, o: Opnd, ptr: u8) {
        if let Opnd::Cell(s) = o {
            self.asm.load(ptr, RDI, 8 * s as i32);
        }
    }

    fn limb(&mut self, reg: u8, o: Opnd, i: usize, ptr: u8) {
        let off = 8 * i as i32;
        match o {
            Opnd::Frame(d) => self.asm.load(reg, RBP, d + off),
            Opnd::Arg(p) => self.asm.load(reg, RSI, 32 * p as i32 + off),
            Opnd::Cell(_) => self.asm.load(reg, ptr, off),
            Opnd::Imm(v) => self.asm.mov_imm(reg, v.0[i]),
        }
    }

    fn load_res(&mut self, o: Opnd) {
        self.prep(o, LPTR);
        for (i, r) in RES.iter().enumerate() {
            self.limb(*r, o, i, LPTR);
        }
    }

    fn store_res(&mut self, o: Opnd) {
        self.prep(o, LPTR);
        for (i, r) in RES.iter().enumerate() {
            let off = 8 * i as i32;
            match o {
                Opnd::Frame(d) => self.asm.store(RBP, d + off, *r),
                Opnd::Cell(_) => self.asm.store(LPTR, off, *r),
                Opnd::Arg(_) | Opnd::Imm(_) => unreachable!("not an lvalue"),
            }
        }
    }

    /// RES = l + r (or l - r); traps on carry or borrow.
    fn arith(&mut self, add: bool, l: Opnd, r: Opnd) {
        self.prep(l, LPTR);
        self.prep(r, RPTR);
        for (i, res) in RES.iter().enumerate() {
            self.limb(*res, l, i, LPTR);
            self.limb(SCR, r, i, RPTR);
            let op = match (add, i == 0) {
                (true, true) => ADD,
                (true, false) => ADC,
                (false, true) => SUB,
                (false, false) => SBB,
            };
            self.asm.alu(op, *res, SCR);
        }
        let trap = self.trap;
        self.asm.jcc(CC_B, trap);
    }

    /// Carry set iff a < b.
    fn sub_chain(&mut self, a: Opnd, b: Opnd) {
        self.prep(a, LPTR);
        self.prep(b, RPTR);
        for i in 0..4 {
            self.limb(RAX, a, i, LPTR);
            self.limb(SCR, b, i, RPTR);
            self.asm.alu(if i == 0 { SUB } else { SBB }, RAX, SCR);
        }
    }

    /// Zero flag set iff a == b.
    fn eq_chain(&mut self, a: Opnd, b: Opnd) {
        self.prep(a, LPTR);
        self.prep(b, RPTR);
        self.limb(RAX, a, 0, LPTR);
        self.limb(SCR, b, 0, RPTR);
        self.asm.alu(XOR, RAX, SCR);
        for i in 1..4 {
            self.limb(R10, a, i, LPTR);
            self.limb(SCR, b, i, RPTR);
            self.asm.alu(XOR, R10, SCR);
            self.asm.alu(OR, RAX, R10);
        }
    }

    fn eval(&mut self, id: ExprId) -> Opnd {
        match self.prog.exprs[id as usize] {
            Expr::Lit(v) => Opnd::Imm(v),
            Expr::Param(p) => Opnd::Arg(p),
            Expr::Local(l) => self.local(l),
            Expr::Scalar(s) => Opnd::Cell(self.slot(Slot::Scalar(s))),
            Expr::Map(m) => Opnd::Cell(self.slot(Slot::Map(m))),
            Expr::Sum(_) => unreachable!("the parser allows sum() only in invariants"),
            Expr::Add(a, b) | Expr::Sub(a, b) => {
                let add = matches!(self.prog.exprs[id as usize], Expr::Add(..));
                let l = self.eval(a);
                let r = self.eval(b);
                self.arith(add, l, r);
                let t = self.temp();
                self.store_res(t);
                t
            }
        }
    }

    /// Fall through when every atom holds, else jump to f.
    fn cond(&mut self, cond: &[Atom], f: Label) {
        for a in cond {
            match *a {
                Atom::Addr { eq, a, b } => {
                    self.eq_chain(Opnd::Arg(a), Opnd::Arg(b));
                    self.asm.jcc(if eq { CC_NE } else { CC_E }, f);
                }
                Atom::Cmp { op, l, r } => {
                    let l = self.eval(l);
                    let r = self.eval(r);
                    match op {
                        CmpOp::Lt => {
                            self.sub_chain(l, r);
                            self.asm.jcc(CC_AE, f);
                        }
                        CmpOp::Ge => {
                            self.sub_chain(l, r);
                            self.asm.jcc(CC_B, f);
                        }
                        CmpOp::Gt => {
                            self.sub_chain(r, l);
                            self.asm.jcc(CC_AE, f);
                        }
                        CmpOp::Le => {
                            self.sub_chain(r, l);
                            self.asm.jcc(CC_B, f);
                        }
                        CmpOp::Eq => {
                            self.eq_chain(l, r);
                            self.asm.jcc(CC_NE, f);
                        }
                        CmpOp::Ne => {
                            self.eq_chain(l, r);
                            self.asm.jcc(CC_E, f);
                        }
                    }
                }
            }
        }
    }

    fn stmts(&mut self, list: &[Stmt]) {
        for s in list {
            self.temps = 0;
            match &s.kind {
                StmtKind::Require { cond, err } => {
                    let f = self.asm.label();
                    self.cond(cond, f);
                    let k = self.errors.iter().position(|e| e == err).expect("error collected") + 1;
                    self.reverts.push((f, k as u32));
                }
                StmtKind::Let { local, expr } => {
                    let v = self.eval(*expr);
                    self.load_res(v);
                    let dst = self.local(*local);
                    self.store_res(dst);
                }
                StmtKind::Assign { target, op, expr } => {
                    let v = self.eval(*expr);
                    let cell = Opnd::Cell(self.slot(lvalue_slot(*target)));
                    match op {
                        AssignOp::Set => self.load_res(v),
                        AssignOp::Add => self.arith(true, cell, v),
                        AssignOp::Sub => self.arith(false, cell, v),
                    }
                    self.store_res(cell);
                }
                StmtKind::If { cond, then, else_ } => {
                    let f = self.asm.label();
                    self.cond(cond, f);
                    self.stmts(then);
                    if else_.is_empty() {
                        self.asm.bind(f);
                    } else {
                        let end = self.asm.label();
                        self.asm.jmp(end);
                        self.asm.bind(f);
                        self.stmts(else_);
                        self.asm.bind(end);
                    }
                }
            }
        }
    }
}

fn lvalue_slot(t: LValue) -> Slot {
    match t {
        LValue::Scalar(s) => Slot::Scalar(s),
        LValue::Map(m) => Slot::Map(m),
    }
}

/// The operation's slots in order of first use.
pub fn collect_slots(prog: &Program, op: &Op) -> Vec<Slot> {
    fn expr(prog: &Program, id: ExprId, out: &mut Vec<Slot>) {
        let s = match prog.exprs[id as usize] {
            Expr::Scalar(s) => Slot::Scalar(s),
            Expr::Map(m) => Slot::Map(m),
            Expr::Add(a, b) | Expr::Sub(a, b) => {
                expr(prog, a, out);
                expr(prog, b, out);
                return;
            }
            Expr::Lit(_) | Expr::Param(_) | Expr::Local(_) | Expr::Sum(_) => return,
        };
        if !out.contains(&s) {
            out.push(s);
        }
    }
    fn cond(prog: &Program, c: &[Atom], out: &mut Vec<Slot>) {
        for a in c {
            if let Atom::Cmp { l, r, .. } = *a {
                expr(prog, l, out);
                expr(prog, r, out);
            }
        }
    }
    fn stmts(prog: &Program, list: &[Stmt], out: &mut Vec<Slot>) {
        for s in list {
            match &s.kind {
                StmtKind::Require { cond: c, .. } => cond(prog, c, out),
                StmtKind::Let { expr: e, .. } => expr(prog, *e, out),
                StmtKind::Assign { target, expr: e, .. } => {
                    expr(prog, *e, out);
                    let t = lvalue_slot(*target);
                    if !out.contains(&t) {
                        out.push(t);
                    }
                }
                StmtKind::If { cond: c, then, else_ } => {
                    cond(prog, c, out);
                    stmts(prog, then, out);
                    stmts(prog, else_, out);
                }
            }
        }
    }
    let mut out = Vec::new();
    stmts(prog, &op.body, &mut out);
    out
}

/// The checks-before-effects rule, syntactically: no require may follow a
/// write on any path. Returns whether the block may write.
fn check_effects(list: &[Stmt], mut written: bool) -> Result<bool, String> {
    for s in list {
        match &s.kind {
            StmtKind::Require { .. } if written => {
                return Err(format!("line {}: `{}` follows a state write", s.line, s.text));
            }
            StmtKind::Require { .. } | StmtKind::Let { .. } => {}
            StmtKind::Assign { .. } => written = true,
            StmtKind::If { then, else_, .. } => {
                let t = check_effects(then, written)?;
                let e = check_effects(else_, written)?;
                written = t || e;
            }
        }
    }
    Ok(written)
}

/// Compile every operation of a checked program to x86-64.
pub fn compile(prog: &Program) -> Result<Compiled, String> {
    let errors = prog.errors();
    let mut asm = Asm::default();
    let mut ops = Vec::new();
    for op in &prog.ops {
        check_effects(&op.body, false).map_err(|e| format!("op `{}`: {e}", op.name))?;
        let slots = collect_slots(prog, op);
        if slots.len() > MAX_SLOTS {
            return Err(format!("op `{}`: more than {MAX_SLOTS} cells", op.name));
        }
        asm.align(16);
        let offset = asm.code.len();
        asm.push_rbp();
        asm.mov_rbp_rsp();
        let frame_at = asm.sub_rsp();
        // A let declared in a branch the path skips reads 0, as in the
        // interpreter and the checker: zero every local's slot up front.
        if !op.locals.is_empty() {
            asm.xor_eax_eax();
            for l in 0..op.locals.len() as i32 {
                for limb in 0..4 {
                    asm.store(RBP, -32 * (l + 1) + 8 * limb, RAX);
                }
            }
        }
        let epilogue = asm.label();
        let trap = asm.label();
        let mut g = Gen {
            prog,
            asm: &mut asm,
            errors: &errors,
            slots: slots.clone(),
            n_locals: op.locals.len(),
            temps: 0,
            max_temps: 0,
            trap,
            reverts: Vec::new(),
        };
        g.stmts(&op.body);
        let frame = (32 * (g.n_locals + g.max_temps)).next_multiple_of(16);
        let reverts = std::mem::take(&mut g.reverts);
        asm.xor_eax_eax();
        asm.bind(epilogue);
        asm.leave_ret();
        for (l, k) in reverts {
            asm.bind(l);
            asm.mov_imm(RAX, k as u64);
            asm.jmp(epilogue);
        }
        asm.bind(trap);
        asm.ud2();
        asm.patch_i32(frame_at, frame as i32);
        ops.push(OpCode {
            name: op.name.clone(),
            offset,
            len: asm.code.len() - offset,
            n_params: op.params.len(),
            slots,
        });
    }
    Ok(Compiled { code: asm.finish(), ops, errors })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodings() {
        let mut a = Asm::default();
        a.load(RAX, RDI, 8); // mov rax, [rdi+8]
        a.load(R8, RSI, 0x40); // mov r8, [rsi+0x40]
        a.store(R9, 0, R11); // mov [r9], r11
        a.load(RCX, RBP, -200); // mov rcx, [rbp-200]
        a.alu(ADC, R10, R8); // adc r10, r8
        a.alu(SUB, RAX, R8); // sub rax, r8
        a.mov_imm(R8, 7); // mov r8d, 7
        a.mov_imm(RAX, u64::MAX); // movabs rax, -1
        let want: &[u8] = &[
            0x48, 0x8b, 0x47, 0x08, //
            0x4c, 0x8b, 0x46, 0x40, //
            0x4d, 0x89, 0x19, //
            0x48, 0x8b, 0x8d, 0x38, 0xff, 0xff, 0xff, //
            0x4d, 0x11, 0xc2, //
            0x4c, 0x29, 0xc0, //
            0x41, 0xb8, 7, 0, 0, 0, //
            0x48, 0xb8, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        ];
        assert_eq!(a.finish(), want);
    }

    #[test]
    fn jumps_resolve() {
        let mut a = Asm::default();
        let l = a.label();
        a.jcc(CC_B, l);
        a.ud2();
        a.bind(l);
        a.jmp(l);
        assert_eq!(a.finish(), [0x0f, 0x82, 2, 0, 0, 0, 0x0f, 0x0b, 0xe9, 0xfb, 0xff, 0xff, 0xff]);
    }
}

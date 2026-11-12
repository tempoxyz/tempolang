//! Rung 8 groundwork of docs/SELFHOST.md: the stage0 forms of
//! src-tl/x86.tl (the asm_* functions after "Stage0 forms"), against the
//! bytes stage0's emitter (Gen in src/tl0/mod.rs) writes. Gen keeps its
//! encoder private, so this file mirrors it: Ref below writes each form's
//! bytes exactly as mod.rs writes them (line numbers cited). Random
//! sequences go through both and must match byte for byte; then whole
//! programs are compiled with tlc build0 and their code segment must be
//! exactly what the same form sequence encodes on both sides.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::fmt::Write as _;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;

/// src/tl0/mod.rs DATA_BASE, the depth counter's address (DEPTH_ADDR).
const DEPTH_ADDR: u64 = 0x1000_0000;
/// src/tl0/mod.rs MAX_DEPTH.
const MAX_DEPTH: u64 = 10_000;
/// src/tl0/mod.rs HDR: the ELF header and two program headers.
const HDR: usize = 64 + 2 * 56;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn tmp() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tl0-x86-stage0-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn build0(files: &[PathBuf], exe: &Path) {
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").args(files).arg("-o").arg(exe).output().unwrap();
    assert!(out.status.success(), "build0: {}", String::from_utf8_lossy(&out.stderr));
}

fn encoder() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let exe = tmp().join("x86_asm");
        let r = root().join("src-tl");
        build0(&[r.join("rt.tl"), r.join("x86.tl"), r.join("drivers/x86_asm.tl")], &exe);
        exe
    })
}

fn run(stdin: &str) -> (i32, String) {
    let mut child = Command::new(encoder()).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.as_bytes().to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code().unwrap_or(-1), String::from_utf8(out.stdout).unwrap())
}

/// One driver line: a form number (src-tl/drivers/x86_asm.tl) and its
/// arguments. Forms 4..7 (label, bind, jcc, jmp) are shared with Asm and
/// are also Gen's label, bind, jcc and jmp.
#[derive(Clone, Debug)]
struct Ins(u32, Vec<i128>);

/// The stage0 forms, by driver number (16 + index).
const FORMS: [&str; 69] = [
    "call",
    "movabs_rax",
    "movabs_rcx",
    "frame_load",
    "frame_store",
    "syscall",
    "push_rax",
    "pop_rax",
    "pop_rcx",
    "pop_rdx",
    "pop_rsi",
    "pop_rdi",
    "pop_rbp",
    "ret",
    "mov_rdi_rax",
    "mov_rcx_rax",
    "mov_rax_rsi",
    "mov_rax_rdx",
    "mov_rsp_rbp",
    "test_rax",
    "test_rcx",
    "cmp_rax_rcx",
    "cmp_rdx_rax",
    "cmp_rax_255",
    "cmp_rcx_63",
    "add_rax_rcx",
    "sub_rax_rcx",
    "and_rax_rcx",
    "or_rax_rcx",
    "xor_rax_rcx",
    "add_rax_rdx",
    "add_rsi_rax",
    "sub_rax_1",
    "mul_rcx",
    "div_rcx",
    "xor_edx_edx",
    "shl_rax_cl",
    "shr_rax_cl",
    "imul_rax_imm32",
    "load_rax_mrax",
    "movzx_eax_mrax",
    "store_mrcx_rax",
    "store_mrcx_al",
    "setcc",
    "movzx_eax_al",
    "add_rsp_imm32",
    "depth_inc",
    "depth_dec",
    "prologue",
    "patch_frame",
    "depth_guard",
    "epilogue",
    "sys_exit",
    "start",
    "sys_rw",
    "call_args",
    "not",
    "truthy",
    "bin_operands",
    "cmp_set",
    "add_checked",
    "sub_checked",
    "mul_checked",
    "divmod",
    "shift",
    "index",
    "field",
    "store_u8",
    "fuel_step",
];

fn script(prog: &[Ins]) -> String {
    let mut s = String::new();
    for Ins(f, a) in prog {
        let _ = write!(s, "{f}");
        for x in a {
            let _ = write!(s, " {x}");
        }
        s.push('\n');
    }
    s
}

/// A mirror of Gen's encoding in src/tl0/mod.rs.
#[derive(Default)]
struct Ref {
    code: Vec<u8>,
    labels: Vec<Option<usize>>,
    fixups: Vec<(usize, usize)>,
}

impl Ref {
    // mod.rs:176-219: b, label, bind, rel, jmp, jcc, mov_rax, mov_rcx,
    // frame_load, frame_store.
    fn b(&mut self, bytes: &[u8]) {
        self.code.extend_from_slice(bytes);
    }
    fn label(&mut self) {
        self.labels.push(None);
    }
    fn bind(&mut self, l: usize) {
        assert!(self.labels[l].is_none());
        self.labels[l] = Some(self.code.len());
    }
    fn rel(&mut self, l: usize) {
        assert!(l < self.labels.len());
        self.fixups.push((self.code.len(), l));
        self.b(&[0; 4]);
    }
    fn jmp(&mut self, l: usize) {
        self.b(&[0xe9]);
        self.rel(l);
    }
    fn jcc(&mut self, cc: u8, l: usize) {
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
    fn u32(&mut self, v: u32) {
        self.b(&v.to_le_bytes());
    }

    fn apply(&mut self, Ins(f, a): &Ins) {
        let u = |i: usize| a[i] as u64;
        let i32_ = |i: usize| a[i] as i32;
        let l = |i: usize| a[i] as usize;
        match *f {
            4 => self.label(),
            5 => self.bind(l(0)),
            6 => self.jcc(a[0] as u8, l(1)),
            7 => self.jmp(l(0)),
            // mod.rs:560-561 (and _start, 226-227)
            16 => {
                self.b(&[0xe8]);
                self.rel(l(0));
            }
            17 => self.mov_rax(u(0)),
            18 => self.mov_rcx(u(0)),
            19 => self.frame_load(i32_(0)),
            20 => self.frame_store(i32_(0)),
            21 => self.b(&[0x0f, 0x05]),                // mod.rs:230, 547
            22 => self.b(&[0x50]),                      // mod.rs:315, 458, 536
            23 => self.b(&[0x58]),                      // mod.rs:460
            24 => self.b(&[0x59]),                      // mod.rs:317, 409
            25 => self.b(&[0x5a]),                      // mod.rs:538
            26 => self.b(&[0x5e]),                      // mod.rs:538
            27 => self.b(&[0x5f]),                      // mod.rs:538
            28 => self.b(&[0x5d]),                      // mod.rs:276
            29 => self.b(&[0xc3]),                      // mod.rs:276
            30 => self.b(&[0x48, 0x89, 0xc7]),          // mod.rs:228
            31 => self.b(&[0x48, 0x89, 0xc1]),          // mod.rs:460
            32 => self.b(&[0x48, 0x89, 0xf0]),          // mod.rs:539
            33 => self.b(&[0x48, 0x89, 0xd0]),          // mod.rs:480
            34 => self.b(&[0x48, 0x89, 0xec]),          // mod.rs:276
            35 => self.b(&[0x48, 0x85, 0xc0]),          // mod.rs:333
            36 => self.b(&[0x48, 0x85, 0xc9]),          // mod.rs:476
            37 => self.b(&[0x48, 0x39, 0xc8]),          // mod.rs:404
            38 => self.b(&[0x48, 0x39, 0xc2]),          // mod.rs:259
            39 => self.b(&[0x48, 0x3d, 0xff, 0, 0, 0]), // mod.rs:321
            40 => self.b(&[0x48, 0x83, 0xf9, 0x3f]),    // mod.rs:487
            41 => self.b(&[0x48, 0x01, 0xc8]),          // mod.rs:419, 464
            42 => self.b(&[0x48, 0x29, 0xc8]),          // mod.rs:468
            43 => self.b(&[0x48, 0x21, 0xc8]),          // mod.rs:483
            44 => self.b(&[0x48, 0x09, 0xc8]),          // mod.rs:484
            45 => self.b(&[0x48, 0x31, 0xc8]),          // mod.rs:485
            46 => self.b(&[0x48, 0x01, 0xd0]),          // mod.rs:539
            47 => self.b(&[0x48, 0x01, 0xc6]),          // mod.rs:545
            48 => self.b(&[0x48, 0x83, 0xe8, 0x01]),    // mod.rs:360
            49 => self.b(&[0x48, 0xf7, 0xe1]),          // mod.rs:472
            50 => self.b(&[0x48, 0xf7, 0xf1]),          // mod.rs:478
            51 => self.b(&[0x31, 0xd2]),                // mod.rs:478
            52 => self.b(&[0x48, 0xd3, 0xe0]),          // mod.rs:489
            53 => self.b(&[0x48, 0xd3, 0xe8]),          // mod.rs:489
            // mod.rs:407-408
            54 => {
                self.b(&[0x48, 0x69, 0xc0]);
                self.u32(a[0] as u32);
            }
            55 => self.b(&[0x48, 0x8b, 0x00]), // mod.rs:435
            56 => self.b(&[0x0f, 0xb6, 0x00]), // mod.rs:436
            57 => self.b(&[0x48, 0x89, 0x01]), // mod.rs:319
            58 => self.b(&[0x88, 0x01]),       // mod.rs:324
            // mod.rs:441, 450, 501: 0f 9x c0
            59 => self.b(&[0x0f, 0x90 | (a[0] as u8 & 15), 0xc0]),
            60 => self.b(&[0x0f, 0xb6, 0xc0]), // mod.rs:441
            // mod.rs:563-564
            61 => {
                self.b(&[0x48, 0x81, 0xc4]);
                self.u32(a[0] as u32);
            }
            // mod.rs:256-257
            62 => {
                self.mov_rcx(DEPTH_ADDR);
                self.b(&[0x48, 0x8b, 0x11, 0x48, 0x83, 0xc2, 0x01, 0x48, 0x89, 0x11]);
            }
            // mod.rs:274-275
            63 => {
                self.mov_rcx(DEPTH_ADDR);
                self.b(&[0x48, 0x8b, 0x11, 0x48, 0x83, 0xea, 0x01, 0x48, 0x89, 0x11]);
            }
            // mod.rs:251-254
            64 => {
                self.b(&[0x55, 0x48, 0x89, 0xe5]);
                self.b(&[0x48, 0x81, 0xec]);
                self.b(&[0; 4]);
            }
            // mod.rs:277-278
            65 => {
                let at = l(0);
                let frame = (8 * a[1] as i32 + 15) & !15;
                self.code[at..at + 4].copy_from_slice(&frame.to_le_bytes());
            }
            // mod.rs:256-261
            66 => {
                self.mov_rcx(DEPTH_ADDR);
                self.b(&[0x48, 0x8b, 0x11, 0x48, 0x83, 0xc2, 0x01, 0x48, 0x89, 0x11]);
                self.mov_rax(MAX_DEPTH);
                self.b(&[0x48, 0x39, 0xc2]);
                self.jcc(7, l(0));
            }
            // mod.rs:274-276
            67 => {
                self.mov_rcx(DEPTH_ADDR);
                self.b(&[0x48, 0x8b, 0x11, 0x48, 0x83, 0xea, 0x01, 0x48, 0x89, 0x11]);
                self.b(&[0x48, 0x89, 0xec, 0x5d, 0xc3]);
            }
            // mod.rs:515-518
            68 => {
                self.b(&[0x48, 0x89, 0xc7]);
                self.mov_rax(60);
                self.b(&[0x0f, 0x05]);
            }
            // mod.rs:226-233
            69 => {
                self.b(&[0xe8]);
                self.rel(l(0));
                self.b(&[0x48, 0x89, 0xc7]);
                self.mov_rax(60);
                self.b(&[0x0f, 0x05]);
                self.bind(l(1));
                self.b(&[0x0f, 0x0b]);
            }
            // mod.rs:538-547
            70 => {
                self.b(&[0x5a, 0x5e, 0x5f]);
                self.b(&[0x48, 0x89, 0xf0, 0x48, 0x01, 0xd0]);
                self.jcc(2, l(3));
                self.mov_rcx(u(1));
                self.b(&[0x48, 0x39, 0xc8]);
                self.jcc(7, l(3));
                self.mov_rax(u(2));
                self.b(&[0x48, 0x01, 0xc6]);
                self.mov_rax(u(0));
                self.b(&[0x0f, 0x05]);
            }
            // mod.rs:560-565
            71 => {
                self.b(&[0xe8]);
                self.rel(l(0));
                let np = a[1] as u32;
                if np > 0 {
                    self.b(&[0x48, 0x81, 0xc4]);
                    self.b(&(8 * np).to_le_bytes());
                }
            }
            72 => self.b(&[0x48, 0x85, 0xc0, 0x0f, 0x94, 0xc0, 0x0f, 0xb6, 0xc0]), // mod.rs:441
            73 => self.b(&[0x48, 0x85, 0xc0, 0x0f, 0x95, 0xc0, 0x0f, 0xb6, 0xc0]), // mod.rs:450
            74 => self.b(&[0x48, 0x89, 0xc1, 0x58]),                               // mod.rs:460
            75 => self.b(&[0x48, 0x39, 0xc8, 0x0f, 0x90 | (a[0] as u8 & 15), 0xc0, 0x0f, 0xb6, 0xc0]), // mod.rs:501
            // mod.rs:464-473
            76..=78 => {
                self.b(&[[0x48, 0x01, 0xc8], [0x48, 0x29, 0xc8], [0x48, 0xf7, 0xe1]][*f as usize - 76]);
                self.jcc(2, l(0));
            }
            // mod.rs:476-481
            79 => {
                self.b(&[0x48, 0x85, 0xc9]);
                self.jcc(4, l(1));
                self.b(&[0x31, 0xd2, 0x48, 0xf7, 0xf1]);
                if a[0] != 0 {
                    self.b(&[0x48, 0x89, 0xd0]);
                }
            }
            // mod.rs:487-489
            80 => {
                self.b(&[0x48, 0x83, 0xf9, 0x3f]);
                self.jcc(7, l(1));
                self.b(&[0x48, 0xd3, if a[0] != 0 { 0xe0 } else { 0xe8 }]);
            }
            // mod.rs:403-409
            81 => {
                self.mov_rcx(u(0));
                self.b(&[0x48, 0x39, 0xc8]);
                self.jcc(3, l(2));
                self.b(&[0x48, 0x69, 0xc0]);
                self.b(&(a[1] as u32).to_le_bytes());
                self.b(&[0x59, 0x48, 0x01, 0xc8]);
            }
            // mod.rs:418-419
            82 => {
                self.mov_rcx(u(0));
                self.b(&[0x48, 0x01, 0xc8]);
            }
            // mod.rs:321-324
            83 => {
                self.b(&[0x48, 0x3d, 0xff, 0, 0, 0]);
                self.jcc(7, l(0));
                self.b(&[0x88, 0x01]);
            }
            // mod.rs:356-361
            84 => {
                self.frame_load(i32_(0));
                self.b(&[0x48, 0x85, 0xc0]);
                self.jcc(4, l(1));
                self.b(&[0x48, 0x83, 0xe8, 0x01]);
                self.frame_store(i32_(0));
            }
            _ => panic!("form {f}"),
        }
    }

    // mod.rs:239-243
    fn finish(mut self) -> Vec<u8> {
        for &(at, l) in &self.fixups {
            let t = self.labels[l].expect("bound label");
            let rel = (t as i64 - (at as i64 + 4)) as i32;
            self.code[at..at + 4].copy_from_slice(&rel.to_le_bytes());
        }
        self.code
    }
}

fn ref_encode(prog: &[Ins]) -> Vec<u8> {
    let mut r = Ref::default();
    for i in prog {
        r.apply(i);
    }
    r.finish()
}

fn hex(b: &[u8]) -> String {
    let mut s: String = b.iter().map(|x| format!("{x:02x}")).collect();
    s.push('\n');
    s
}

fn agree(prog: &[Ins]) -> Vec<u8> {
    let want = ref_encode(prog);
    let (code, got) = run(&script(prog));
    assert_eq!(code, 0, "tl0 refused:\n{}", script(prog));
    assert_eq!(got, hex(&want), "bytes differ for:\n{}", script(prog));
    want
}

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
    fn pick<T: Copy>(&mut self, xs: &[T]) -> T {
        xs[self.below(xs.len() as u64) as usize]
    }
}

fn disp(r: &mut Rng) -> i128 {
    match r.below(5) {
        0 => 0,
        1 => r.pick(&[-129, -128, -127, -1, 1, 16, 24, 127, 128, i32::MIN, i32::MAX]) as i128,
        2 => -8 * (r.below(64) as i128 + 1),
        _ => r.next() as i32 as i128,
    }
}

fn imm64(r: &mut Rng) -> i128 {
    (match r.below(4) {
        0 => r.pick(&[0, 1, 60, u32::MAX as u64, u32::MAX as u64 + 1, u64::MAX, 1 << 63]),
        1 => r.below(256),
        _ => r.next(),
    }) as i128
}

fn imm32u(r: &mut Rng) -> i128 {
    if r.below(2) == 0 { r.pick(&[1, 8, 16, 255, 0x8000_0000, u32::MAX]) as i128 } else { r.below(1 << 32) as i128 }
}

/// A random valid sequence of about n stage0 forms (with labels, binds and
/// the shared jcc/jmp): every label bound once, patches on prologues.
fn program(r: &mut Rng, n: usize) -> Vec<Ins> {
    let mut prog = vec![Ins(4, vec![])];
    let mut rf = Ref::default();
    rf.label();
    let mut bound = vec![false];
    let mut prologues: Vec<usize> = Vec::new();
    for _ in 0..n {
        let nl = bound.len() as u64;
        let lab = r.below(nl) as i128;
        let f = r.below(FORMS.len() as u64 + 4) as u32;
        let ins = if f >= FORMS.len() as u32 {
            match f - FORMS.len() as u32 {
                0 => Ins(4, vec![]),
                1 => match bound.iter().position(|b| !b) {
                    Some(l) => Ins(5, vec![l as i128]),
                    None => Ins(4, vec![]),
                },
                2 => Ins(6, vec![r.below(16) as i128, lab]),
                _ => Ins(7, vec![lab]),
            }
        } else {
            let f = 16 + f;
            let a = match f {
                16 | 66 | 76 | 77 | 78 | 83 => vec![lab],
                17 | 18 | 82 => vec![imm64(r)],
                19 | 20 => vec![disp(r)],
                54 | 61 => vec![if r.below(2) == 0 { disp(r) } else { imm32u(r) }],
                59 | 75 => vec![r.below(16) as i128],
                65 => match prologues.last() {
                    Some(_) => vec![r.pick(&prologues) as i128, r.below(300) as i128],
                    None => {
                        prog.push(Ins(64, vec![]));
                        prologues.push(rf.code.len() + 7);
                        rf.apply(prog.last().unwrap());
                        vec![prologues[0] as i128, r.below(300) as i128]
                    }
                },
                69 => match bound.iter().position(|b| !b) {
                    Some(t) => vec![lab, t as i128],
                    None => {
                        prog.push(Ins(4, vec![]));
                        rf.label();
                        bound.push(false);
                        vec![lab, nl as i128]
                    }
                },
                70 => vec![r.below(2) as i128, imm64(r), imm64(r), lab],
                71 => vec![lab, r.below(12) as i128],
                79 | 80 => vec![r.below(2) as i128, lab],
                81 => vec![imm64(r), imm32u(r), lab],
                84 => vec![disp(r), lab],
                _ => vec![],
            };
            Ins(f, a)
        };
        match &ins {
            Ins(4, _) => bound.push(false),
            Ins(5, a) => bound[a[0] as usize] = true,
            Ins(69, a) => bound[a[1] as usize] = true,
            Ins(64, _) => prologues.push(rf.code.len() + 7),
            _ => {}
        }
        rf.apply(&ins);
        prog.push(ins);
    }
    for (l, b) in bound.iter().enumerate() {
        if !b {
            prog.push(Ins(22, vec![]));
            prog.push(Ins(5, vec![l as i128]));
        }
    }
    prog
}

#[test]
fn random_stage0_sequences_match_byte_for_byte() {
    let mut r = Rng(0x51ed_270b_8a3c_4f19);
    let mut seen = [0usize; FORMS.len()];
    let mut bytes = 0;
    for k in 0..300 {
        let n = [1, 4, 16, 60, 250][k % 5];
        let prog = program(&mut r, n);
        for Ins(f, _) in &prog {
            if *f >= 16 {
                seen[*f as usize - 16] += 1;
            }
        }
        bytes += agree(&prog).len();
    }
    let missing: Vec<&str> = FORMS.iter().zip(seen).filter(|(_, n)| *n == 0).map(|(f, _)| *f).collect();
    assert!(missing.is_empty(), "forms never generated: {missing:?}");
    eprintln!("stage0 forms matched: {} ({bytes} bytes compared)", FORMS.len());
}

#[test]
fn fixed_vectors() {
    let i = |f: u32, a: &[i128]| Ins(f, a.to_vec());
    let cases: Vec<(Vec<Ins>, &str)> = vec![
        (vec![i(19, &[-8])], "488b85f8ffffff"),
        (vec![i(20, &[24])], "48898518000000"),
        (vec![i(17, &[60])], "48b83c00000000000000"),
        (vec![i(4, &[]), i(16, &[0]), i(5, &[0])], "e800000000"),
        (vec![i(75, &[2])], "4839c80f92c00fb6c0"),
        (vec![i(4, &[]), i(71, &[0, 3]), i(5, &[0])], "e8070000004881c418000000"),
        (vec![i(64, &[]), i(65, &[7, 3])], "554889e54881ec20000000"),
    ];
    for (prog, want) in cases {
        let (_, got) = run(&script(&prog));
        assert_eq!(got.trim(), want, "{}", script(&prog));
        agree(&prog);
    }
}

/// Builds a form sequence while tracking code positions (for patch_frame).
#[derive(Default)]
struct Builder {
    prog: Vec<Ins>,
    rf: Ref,
}

impl Builder {
    fn i(&mut self, f: u32, a: &[i128]) -> &mut Self {
        let ins = Ins(f, a.to_vec());
        self.rf.apply(&ins);
        self.prog.push(ins);
        self
    }
    fn label(&mut self) -> i128 {
        self.i(4, &[]);
        self.rf.labels.len() as i128 - 1
    }
    /// Gen::func's start: bind the entry, a ret label, prologue, depth
    /// guard. Returns (ret label, frame position).
    fn func(&mut self, entry: i128, trap: i128) -> (i128, i128) {
        self.i(5, &[entry]);
        let ret = self.label();
        let pos = self.rf.code.len() as i128 + 7;
        self.i(64, &[]).i(66, &[trap]);
        (ret, pos)
    }
    /// Gen::func's end: rax = 0, bind ret, epilogue, patch the frame.
    fn end(&mut self, ret: i128, pos: i128, slots: i128) {
        self.i(17, &[0]).i(5, &[ret]).i(67, &[]).i(65, &[pos, slots]);
    }
}

/// The code segment of an executable stage0 wrote.
fn stage0_code(name: &str, src: &str) -> (PathBuf, Vec<u8>) {
    let d = tmp();
    let path = d.join(format!("{name}.tl"));
    std::fs::write(&path, src).unwrap();
    let exe = d.join(name);
    build0(&[path], &exe);
    let elf = std::fs::read(&exe).unwrap();
    let filesz = u64::from_le_bytes(elf[64 + 32..64 + 40].try_into().unwrap()) as usize;
    (exe, elf[HDR..filesz].to_vec())
}

#[test]
fn stage0_calls_writes_and_frames() {
    let src = "var buf: [u8; 16];
fn add(a: u64, b: u64) -> u64 {
    let c = a + b;
    return c;
}
fn main() -> u64 {
    buf[0] = 104;
    write(1, buf, 0, 1);
    return add(2, 3);
}
";
    let (exe, code) = stage0_code("calls", src);
    let buf = (DEPTH_ADDR + 8) as i128;
    let mut b = Builder::default();
    // Gen::new: trap, a placeholder ret label, then one label per fn.
    let (trap, _, add, main) = (b.label(), b.label(), b.label(), b.label());
    b.i(69, &[main, trap]);
    // fn add: a at rbp+24, b at rbp+16, c in slot -8.
    let (ret, pos) = b.func(add, trap);
    b.i(19, &[24]).i(22, &[]).i(19, &[16]).i(74, &[]).i(76, &[trap]).i(20, &[-8]);
    b.i(19, &[-8]).i(7, &[ret]);
    b.end(ret, pos, 1);
    // fn main
    let (ret, pos) = b.func(main, trap);
    b.i(17, &[buf]).i(22, &[]).i(17, &[0]).i(81, &[16, 1, trap]);
    b.i(22, &[]).i(17, &[104]).i(24, &[]).i(83, &[trap]);
    for v in [1, 0, 1] {
        b.i(17, &[v]).i(22, &[]);
    }
    b.i(70, &[1, 16, buf, trap]);
    b.i(17, &[2]).i(22, &[]).i(17, &[3]).i(22, &[]).i(71, &[add, 2]).i(7, &[ret]);
    b.end(ret, pos, 0);
    assert_eq!(agree(&b.prog), code, "stage0's code differs from the forms");
    let out = Command::new(&exe).output().unwrap();
    assert_eq!(out.status.code(), Some(5));
    assert_eq!(out.stdout, b"h");
}

#[test]
fn stage0_loops_branches_and_operators() {
    let src = "const N = 4;
struct P {
    x: u64,
    y: u8,
}
var p: P;
var arr: [u64; N];
var buf: [u8; 8];
fn main() -> u64 {
    let i = 0;
    while i < N fuel 10 {
        arr[i] = i * 3;
        i = i + 1;
    }
    if !(i == 4) {
        exit(9);
    } else {
        p.y = 7;
    }
    read(0, buf, 0, 1);
    if (i >= 1) && (p.y != 0) {
        return ((arr[3] / 2) % 5) + ((p.y << 1) - (arr[1] >> 1));
    }
    return (p.x | (buf[0] & 1)) ^ 2;
}
";
    let (exe, code) = stage0_code("loops", src);
    let (p, arr, buf) = ((DEPTH_ADDR + 8) as i128, (DEPTH_ADDR + 24) as i128, (DEPTH_ADDR + 56) as i128);
    let mut b = Builder::default();
    let (trap, _, main) = (b.label(), b.label(), b.label());
    b.i(69, &[main, trap]);
    let (ret, pos) = b.func(main, trap);
    // let i = 0 (slot -8); while with its fuel in slot -16.
    b.i(17, &[0]).i(20, &[-8]);
    b.i(17, &[10]).i(20, &[-16]);
    let (head, end) = (b.label(), b.label());
    b.i(5, &[head]).i(19, &[-8]).i(22, &[]).i(17, &[4]).i(74, &[]).i(75, &[2]);
    b.i(35, &[]).i(6, &[4, end]).i(84, &[-16, trap]);
    // arr[i] = i * 3
    b.i(17, &[arr]).i(22, &[]).i(19, &[-8]).i(81, &[4, 8, trap]);
    b.i(22, &[]).i(19, &[-8]).i(22, &[]).i(17, &[3]).i(74, &[]).i(78, &[trap]).i(24, &[]).i(57, &[]);
    // i = i + 1
    b.i(19, &[-8]).i(22, &[]).i(17, &[1]).i(74, &[]).i(76, &[trap]).i(20, &[-8]);
    b.i(7, &[head]).i(5, &[end]);
    // if !(i == 4) { exit(9) } else { p.y = 7 }
    let (f, end) = (b.label(), b.label());
    b.i(19, &[-8]).i(22, &[]).i(17, &[4]).i(74, &[]).i(75, &[4]).i(72, &[]);
    b.i(35, &[]).i(6, &[4, f]).i(17, &[9]).i(68, &[]).i(7, &[end]).i(5, &[f]);
    b.i(17, &[p]).i(82, &[8]).i(22, &[]).i(17, &[7]).i(24, &[]).i(83, &[trap]).i(5, &[end]);
    // read(0, buf, 0, 1)
    for v in [0, 0, 1] {
        b.i(17, &[v]).i(22, &[]);
    }
    b.i(70, &[0, 8, buf, trap]);
    // if (i >= 1) && (p.y != 0)
    let (f, end) = (b.label(), b.label());
    let (short, aend) = (b.label(), b.label());
    b.i(19, &[-8]).i(22, &[]).i(17, &[1]).i(74, &[]).i(75, &[3]);
    b.i(35, &[]).i(6, &[4, short]);
    b.i(17, &[p]).i(82, &[8]).i(56, &[]).i(22, &[]).i(17, &[0]).i(74, &[]).i(75, &[5]);
    b.i(73, &[]).i(7, &[aend]).i(5, &[short]).i(17, &[0]).i(5, &[aend]);
    b.i(35, &[]).i(6, &[4, f]);
    // return ((arr[3] / 2) % 5) + ((p.y << 1) - (arr[1] >> 1))
    b.i(17, &[arr]).i(22, &[]).i(17, &[3]).i(81, &[4, 8, trap]).i(55, &[]);
    b.i(22, &[]).i(17, &[2]).i(74, &[]).i(79, &[0, trap]);
    b.i(22, &[]).i(17, &[5]).i(74, &[]).i(79, &[1, trap]);
    b.i(22, &[]);
    b.i(17, &[p]).i(82, &[8]).i(56, &[]).i(22, &[]).i(17, &[1]).i(74, &[]).i(80, &[1, trap]);
    b.i(22, &[]);
    b.i(17, &[arr]).i(22, &[]).i(17, &[1]).i(81, &[4, 8, trap]).i(55, &[]);
    b.i(22, &[]).i(17, &[1]).i(74, &[]).i(80, &[0, trap]);
    b.i(74, &[]).i(77, &[trap]);
    b.i(74, &[]).i(76, &[trap]);
    b.i(7, &[ret]).i(7, &[end]).i(5, &[f]).i(5, &[end]);
    // return (p.x | (buf[0] & 1)) ^ 2
    b.i(17, &[p]).i(82, &[0]).i(55, &[]).i(22, &[]);
    b.i(17, &[buf]).i(22, &[]).i(17, &[0]).i(81, &[8, 1, trap]).i(56, &[]);
    b.i(22, &[]).i(17, &[1]).i(74, &[]).i(43, &[]);
    b.i(74, &[]).i(44, &[]);
    b.i(22, &[]).i(17, &[2]).i(74, &[]).i(45, &[]);
    b.i(7, &[ret]);
    b.end(ret, pos, 2);
    assert_eq!(agree(&b.prog), code, "stage0's code differs from the forms");
    let out = Command::new(&exe).stdin(Stdio::null()).output().unwrap();
    assert_eq!(out.status.code(), Some(17));
}

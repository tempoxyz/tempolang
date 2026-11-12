//! Rung 7 groundwork of docs/SELFHOST.md: src-tl/x86.tl, the x86-64
//! encoder written in tl0, against tempolang::x86::Asm. Random instruction
//! sequences are encoded both ways (the tl0 side through the script driver
//! src-tl/drivers/x86_asm.tl) and the bytes must be identical, every form
//! of Asm included; inputs Asm refuses with a panic the tl0 encoder must
//! refuse with a nonzero exit.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::fmt::Write as _;
use std::io::Write;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;

use tempolang::x86::{Asm, Label};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn encoder() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let d = std::env::temp_dir().join(format!("tl0-x86-tests-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        let exe = d.join("x86_asm");
        let r = root().join("src-tl");
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args([r.join("rt.tl"), r.join("x86.tl"), r.join("drivers/x86_asm.tl")])
            .arg("-o")
            .arg(&exe)
            .output()
            .unwrap();
        assert!(out.status.success(), "build0: {}", String::from_utf8_lossy(&out.stderr));
        exe
    })
}

fn run(stdin: &str) -> (i32, String) {
    // Retry while another thread's fork still holds a freshly written
    // executable open for writing (ETXTBSY).
    let mut tries = 0;
    let mut child = loop {
        match Command::new(encoder()).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 100 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            r => break r.unwrap(),
        }
    };
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.as_bytes().to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code().unwrap_or(-1), String::from_utf8(out.stdout).unwrap())
}

/// One call on Asm, as the driver's script numbers it.
#[derive(Clone, Copy, Debug)]
enum Ins {
    Load(u8, u8, i32),
    Store(u8, i32, u8),
    Alu(u8, u8, u8),
    MovImm(u8, u64),
    Label,
    Bind(usize),
    Jcc(u8, usize),
    Jmp(usize),
    PushRbp,
    MovRbpRsp,
    SubRsp,
    Patch(usize, i32),
    XorEaxEax,
    LeaveRet,
    Ud2,
    Align(usize),
}

/// The forms of Asm: every public method that emits or patches code
/// (mov_imm counted once per encoding, label and bind with finish as the
/// fixup form).
const FORMS: [&str; 16] = [
    "load",
    "store",
    "alu",
    "mov_imm r32",
    "mov_imm movabs",
    "label+bind+finish",
    "jcc",
    "jmp",
    "push_rbp",
    "mov_rbp_rsp",
    "sub_rsp",
    "patch_i32",
    "xor_eax_eax",
    "leave_ret",
    "ud2",
    "align",
];

fn form(i: &Ins) -> usize {
    match i {
        Ins::Load(..) => 0,
        Ins::Store(..) => 1,
        Ins::Alu(..) => 2,
        Ins::MovImm(_, v) if *v <= u32::MAX as u64 => 3,
        Ins::MovImm(..) => 4,
        Ins::Label | Ins::Bind(_) => 5,
        Ins::Jcc(..) => 6,
        Ins::Jmp(_) => 7,
        Ins::PushRbp => 8,
        Ins::MovRbpRsp => 9,
        Ins::SubRsp => 10,
        Ins::Patch(..) => 11,
        Ins::XorEaxEax => 12,
        Ins::LeaveRet => 13,
        Ins::Ud2 => 14,
        Ins::Align(_) => 15,
    }
}

fn script(prog: &[Ins]) -> String {
    let mut s = String::new();
    for i in prog {
        let _ = match *i {
            Ins::Load(d, b, x) => writeln!(s, "0 {d} {b} {x}"),
            Ins::Store(b, x, r) => writeln!(s, "1 {b} {x} {r}"),
            Ins::Alu(o, d, r) => writeln!(s, "2 {o} {d} {r}"),
            Ins::MovImm(d, v) => writeln!(s, "3 {d} {v}"),
            Ins::Label => writeln!(s, "4"),
            Ins::Bind(l) => writeln!(s, "5 {l}"),
            Ins::Jcc(c, l) => writeln!(s, "6 {c} {l}"),
            Ins::Jmp(l) => writeln!(s, "7 {l}"),
            Ins::PushRbp => writeln!(s, "8"),
            Ins::MovRbpRsp => writeln!(s, "9"),
            Ins::SubRsp => writeln!(s, "10"),
            Ins::Patch(p, v) => writeln!(s, "11 {p} {v}"),
            Ins::XorEaxEax => writeln!(s, "12"),
            Ins::LeaveRet => writeln!(s, "13"),
            Ins::Ud2 => writeln!(s, "14"),
            Ins::Align(n) => writeln!(s, "15 {n}"),
        };
    }
    s
}

/// Encode with the Rust Asm; None where it panics.
fn rust_encode(prog: &[Ins]) -> Option<Vec<u8>> {
    let r = catch_unwind(AssertUnwindSafe(|| {
        let mut a = Asm::default();
        let mut labels: Vec<Label> = Vec::new();
        for i in prog {
            match *i {
                Ins::Load(d, b, x) => a.load(d, b, x),
                Ins::Store(b, x, r) => a.store(b, x, r),
                Ins::Alu(o, d, r) => a.alu(o, d, r),
                Ins::MovImm(d, v) => a.mov_imm(d, v),
                Ins::Label => labels.push(a.label()),
                Ins::Bind(l) => a.bind(labels[l]),
                Ins::Jcc(c, l) => a.jcc(c, labels[l]),
                Ins::Jmp(l) => a.jmp(labels[l]),
                Ins::PushRbp => a.push_rbp(),
                Ins::MovRbpRsp => a.mov_rbp_rsp(),
                Ins::SubRsp => {
                    a.sub_rsp();
                }
                Ins::Patch(p, v) => a.patch_i32(p, v),
                Ins::XorEaxEax => a.xor_eax_eax(),
                Ins::LeaveRet => a.leave_ret(),
                Ins::Ud2 => a.ud2(),
                Ins::Align(n) => a.align(n),
            }
        }
        a.finish()
    }));
    r.ok()
}

fn hex(b: &[u8]) -> String {
    let mut s: String = b.iter().map(|x| format!("{x:02x}")).collect();
    s.push('\n');
    s
}

/// Both encoders agree: the same bytes, or both refuse.
fn agree(prog: &[Ins]) -> bool {
    let want = rust_encode(prog);
    let (code, got) = run(&script(prog));
    match want {
        Some(bytes) => {
            assert_eq!(code, 0, "tl0 refused what Asm encodes:\n{}", script(prog));
            assert_eq!(got, hex(&bytes), "bytes differ for:\n{}", script(prog));
            true
        }
        None => {
            assert_ne!(code, 0, "tl0 encoded what Asm refuses:\n{}", script(prog));
            false
        }
    }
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

/// A register: mostly 0..16, sometimes any byte (Asm masks like x86.tl).
fn reg(r: &mut Rng) -> u8 {
    if r.below(20) == 0 { r.below(256) as u8 } else { r.below(16) as u8 }
}

/// A base register Asm accepts: never rsp or r12 (or their masked aliases).
fn base(r: &mut Rng) -> u8 {
    loop {
        let b = if r.below(4) == 0 { r.pick(&[5, 13]) } else { reg(r) };
        if b & 7 != 4 {
            return b;
        }
    }
}

fn disp(r: &mut Rng) -> i32 {
    match r.below(6) {
        0 => 0,
        1 => r.pick(&[-129, -128, -127, -1, 1, 126, 127, 128, 255, 256, i32::MIN, i32::MAX, i32::MIN + 1]),
        2 => r.below(256) as i32 - 128,
        3 => -32 * (r.below(40) as i32 + 1) + 8 * r.below(4) as i32,
        _ => r.next() as i32,
    }
}

fn imm(r: &mut Rng) -> u64 {
    match r.below(5) {
        0 => r.pick(&[0, 1, u32::MAX as u64, u32::MAX as u64 + 1, u64::MAX, 1 << 63, 7]),
        1 => r.below(256),
        2 => r.next() & u32::MAX as u64,
        _ => r.next(),
    }
}

const ALU: [u8; 9] = [0x01, 0x11, 0x29, 0x19, 0x31, 0x09, 0x21, 0x39, 0x89];

/// A random valid program of about n instructions: every label is bound
/// once, after or before its jumps; patches land inside the code.
fn program(r: &mut Rng, n: usize) -> Vec<Ins> {
    let mut prog = Vec::new();
    let mut bound: Vec<bool> = Vec::new();
    let mut a = Asm::default();
    let mut labels = Vec::new();
    let mut subs: Vec<usize> = Vec::new();
    for _ in 0..n {
        let i = match r.below(18) {
            0 | 1 => Ins::Load(reg(r), base(r), disp(r)),
            2 | 3 => Ins::Store(base(r), disp(r), reg(r)),
            4 | 5 => Ins::Alu(if r.below(8) == 0 { r.below(256) as u8 } else { r.pick(&ALU) }, reg(r), reg(r)),
            6 => Ins::MovImm(reg(r), imm(r)),
            7 => Ins::Label,
            8 => match bound.iter().position(|b| !b) {
                Some(l) => Ins::Bind(l),
                None => Ins::Label,
            },
            9 | 10 if !bound.is_empty() => {
                let l = r.below(bound.len() as u64) as usize;
                if r.below(2) == 0 { Ins::Jcc(r.below(16) as u8, l) } else { Ins::Jmp(l) }
            }
            11 => Ins::SubRsp,
            12 if !a.code.is_empty() && a.code.len() >= 4 => {
                let p = if !subs.is_empty() && r.below(2) == 0 {
                    r.pick(&subs)
                } else {
                    r.below(a.code.len() as u64 - 3) as usize
                };
                Ins::Patch(p, disp(r))
            }
            13 => r.pick(&[Ins::PushRbp, Ins::MovRbpRsp, Ins::XorEaxEax, Ins::LeaveRet, Ins::Ud2]),
            14 => Ins::Align(r.pick(&[1, 2, 4, 8, 16, 3])),
            _ => Ins::Alu(r.pick(&ALU), reg(r), reg(r)),
        };
        // Track the Rust side as we go, for labels and patch positions.
        match i {
            Ins::Label => {
                labels.push(a.label());
                bound.push(false);
            }
            Ins::Bind(l) => {
                a.bind(labels[l]);
                bound[l] = true;
            }
            Ins::SubRsp => subs.push(a.sub_rsp()),
            Ins::Load(d, b, x) => a.load(d, b, x),
            Ins::Store(b, x, s) => a.store(b, x, s),
            Ins::Alu(o, d, s) => a.alu(o, d, s),
            Ins::MovImm(d, v) => a.mov_imm(d, v),
            Ins::Jcc(c, l) => a.jcc(c, labels[l]),
            Ins::Jmp(l) => a.jmp(labels[l]),
            Ins::Patch(p, v) => a.patch_i32(p, v),
            Ins::PushRbp => a.push_rbp(),
            Ins::MovRbpRsp => a.mov_rbp_rsp(),
            Ins::XorEaxEax => a.xor_eax_eax(),
            Ins::LeaveRet => a.leave_ret(),
            Ins::Ud2 => a.ud2(),
            Ins::Align(k) => a.align(k),
        }
        prog.push(i);
    }
    for (l, b) in bound.iter().enumerate() {
        if !b {
            prog.push(Ins::Ud2);
            prog.push(Ins::Bind(l));
        }
    }
    prog
}

#[test]
fn x86_rs_unit_vectors() {
    // The two tests in src/x86.rs, through the tl0 encoder.
    let prog = [
        Ins::Load(0, 7, 8),
        Ins::Load(8, 6, 0x40),
        Ins::Store(9, 0, 11),
        Ins::Load(1, 5, -200),
        Ins::Alu(0x11, 10, 8),
        Ins::Alu(0x29, 0, 8),
        Ins::MovImm(8, 7),
        Ins::MovImm(0, u64::MAX),
    ];
    assert!(agree(&prog));
    let jumps = [Ins::Label, Ins::Jcc(2, 0), Ins::Ud2, Ins::Bind(0), Ins::Jmp(0)];
    assert!(agree(&jumps));
    assert_eq!(run(&script(&jumps)).1, "0f82020000000f0be9fbffffff\n");
}

#[test]
fn random_sequences_match_byte_for_byte() {
    let mut r = Rng(0x9e37_79b9_7f4a_7c15);
    let mut seen = [0usize; FORMS.len()];
    let mut bytes = 0;
    for k in 0..400 {
        let n = [1, 3, 10, 40, 200][k % 5];
        let prog = program(&mut r, n);
        for i in &prog {
            seen[form(i)] += 1;
        }
        let want = rust_encode(&prog).expect("generated programs are valid");
        bytes += want.len();
        assert!(agree(&prog));
    }
    let missing: Vec<&str> = FORMS.iter().zip(seen).filter(|(_, n)| *n == 0).map(|(f, _)| *f).collect();
    assert!(missing.is_empty(), "forms never generated: {missing:?}");
    eprintln!("encoder forms matched: {} of {} ({bytes} bytes compared)", FORMS.len(), FORMS.len());
}

#[test]
fn long_jumps_and_large_code() {
    // Jumps over more than 127 and 65535 bytes, backward and forward.
    let mut prog = vec![Ins::Label, Ins::Label, Ins::Bind(0), Ins::Jcc(3, 1)];
    for _ in 0..20_000 {
        prog.push(Ins::MovImm(0, u64::MAX));
    }
    prog.extend([Ins::Jmp(0), Ins::Bind(1), Ins::Jmp(0), Ins::Align(16), Ins::Ud2]);
    assert!(agree(&prog));
}

#[test]
fn refuses_what_asm_refuses() {
    let cases: Vec<Vec<Ins>> = vec![
        vec![Ins::Load(0, 4, 0)],
        vec![Ins::Store(12, 8, 1)],
        vec![Ins::Load(3, 0x14, 0)],
        vec![Ins::Label, Ins::Bind(0), Ins::Bind(0)],
        vec![Ins::Label, Ins::Jmp(0)],
        vec![Ins::Ud2, Ins::Patch(0, 1)],
        vec![Ins::SubRsp, Ins::Patch(4, 1)],
    ];
    for c in &cases {
        assert!(!agree(c), "Asm accepted {c:?}");
    }
}

/// Build x86_exe, the driver that emits a whole executable with x86.tl and
/// elf.tl.
fn exe_builder() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let d = std::env::temp_dir().join(format!("tl0-x86-tests-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        let exe = d.join("x86_exe");
        let r = root().join("src-tl");
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args([r.join("rt.tl"), r.join("x86.tl"), r.join("elf.tl"), r.join("drivers/x86_exe.tl")])
            .arg("-o")
            .arg(&exe)
            .output()
            .unwrap();
        assert!(out.status.success(), "build0: {}", String::from_utf8_lossy(&out.stderr));
        exe
    })
}

#[test]
fn emitted_executable_adds_u256() {
    use std::os::unix::fs::PermissionsExt;
    use std::os::unix::process::ExitStatusExt;
    use tempolang::num::U256;
    let d = std::env::temp_dir().join(format!("tl0-x86-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    let mut r = Rng(0x2545_f491_4f6c_dd1d);
    let (mut sums, mut traps) = (0, 0);
    for k in 0..24 {
        let limb = |r: &mut Rng| match r.below(3) {
            0 => u64::MAX,
            1 => 0,
            _ => r.next(),
        };
        let a = U256([limb(&mut r), limb(&mut r), limb(&mut r), limb(&mut r) >> (k % 2)]);
        let b = U256([limb(&mut r), limb(&mut r), limb(&mut r), limb(&mut r) >> (k % 2)]);
        let mut input = Vec::new();
        for v in [a, b] {
            for l in v.0 {
                input.extend_from_slice(&l.to_le_bytes());
            }
        }
        let mut child = Command::new(exe_builder()).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
        child.stdin.take().unwrap().write_all(&input).unwrap();
        let out = child.wait_with_output().unwrap();
        assert!(out.status.success());
        let path = d.join(format!("sum{k}"));
        std::fs::write(&path, &out.stdout).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        let ran = run_fresh(&path);
        match a.checked_add(b) {
            Some(s) => {
                assert!(ran.status.success(), "case {k}: {:?}", ran.status);
                let want: Vec<u8> = s.0.iter().flat_map(|l| l.to_le_bytes()).collect();
                assert_eq!(ran.stdout, want, "case {k}");
                sums += 1;
            }
            None => {
                assert_eq!(ran.status.signal(), Some(4), "case {k}: carry out must trap (SIGILL)");
                traps += 1;
            }
        }
    }
    assert!(sums > 0 && traps > 0, "{sums} sums, {traps} traps");
}

/// Run an executable this process just wrote. Another test thread forking
/// at the moment it was open for writing keeps a write descriptor alive in
/// the child until its exec, so exec here can fail with ETXTBSY; retry.
fn run_fresh(path: &Path) -> std::process::Output {
    for _ in 0..200 {
        match Command::new(path).output() {
            Err(e) if e.raw_os_error() == Some(26) => std::thread::sleep(std::time::Duration::from_millis(5)),
            r => return r.unwrap(),
        }
    }
    panic!("{}: text file busy", path.display());
}

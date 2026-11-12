//! The tl0 port of stage0's ELF writer (src-tl/elf.tl, driven by
//! src-tl/drivers/x86_elf.tl) against stage0's Gen::elf: the files stage0
//! writes for real tl0 programs are split back into code, data and data
//! size, fed to the tl0 writer, and must come back byte for byte. Also
//! random layouts against a Rust restatement of the format, and a tl0-written
//! ELF that still runs like the original.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn dir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tl0-x86-elf-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// tlc build0 with several source files, concatenated in order.
fn build(name: &str, files: &[&Path]) -> PathBuf {
    let exe = dir().join(name);
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").args(files).arg("-o").arg(&exe).output().unwrap();
    assert!(out.status.success(), "{name}: {}", String::from_utf8_lossy(&out.stderr));
    exe
}

/// Build a tl0 program written inline, after rt.tl.
fn build_inline(name: &str, src: &str) -> PathBuf {
    let p = dir().join(format!("{name}.tl"));
    std::fs::write(&p, src).unwrap();
    build(name, &[&root().join("src-tl/rt.tl"), &p])
}

fn run(exe: &Path, stdin: &[u8]) -> (i32, Vec<u8>) {
    let mut child = busy(|| Command::new(exe).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn());
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code().unwrap_or(-1), out.stdout)
}

/// The tl0 ELF writer, built once: tests run in parallel, and rebuilding the
/// file while another test runs it fails with ETXTBSY.
fn writer() -> PathBuf {
    static W: OnceLock<PathBuf> = OnceLock::new();
    W.get_or_init(|| {
        let r = root().join("src-tl");
        build("x86_elf", &[&r.join("rt.tl"), &r.join("elf.tl"), &r.join("drivers/x86_elf.tl")])
    })
    .clone()
}

fn u64_at(f: &[u8], off: usize) -> u64 {
    u64::from_le_bytes(f[off..off + 8].try_into().unwrap())
}

/// Split a stage0 ELF into (code, data, data_size) from its program headers.
fn split(f: &[u8]) -> (Vec<u8>, Vec<u8>, u64) {
    assert_eq!(&f[..4], b"\x7fELF");
    let (ph0, ph1) = (64, 64 + 56);
    let text_filesz = u64_at(f, ph0 + 32) as usize;
    let data_off = u64_at(f, ph1 + 8) as usize;
    let data_filesz = u64_at(f, ph1 + 32) as usize;
    let data_memsz = u64_at(f, ph1 + 40);
    (f[176..text_filesz].to_vec(), f[data_off..data_off + data_filesz].to_vec(), data_memsz)
}

/// The driver's input framing.
fn frame(code: &[u8], data: &[u8], data_size: u64) -> Vec<u8> {
    let mut v = Vec::new();
    v.extend_from_slice(&(code.len() as u64).to_le_bytes());
    v.extend_from_slice(&(data.len() as u64).to_le_bytes());
    v.extend_from_slice(&data_size.to_le_bytes());
    v.extend_from_slice(code);
    v.extend_from_slice(data);
    v
}

fn tl0_elf(writer: &Path, code: &[u8], data: &[u8], data_size: u64) -> Vec<u8> {
    let (code_rc, out) = run(writer, &frame(code, data, data_size));
    assert_eq!(code_rc, 0, "tl0 ELF writer exit code");
    out
}

/// The format restated independently of src/tl0/mod.rs.
fn expected_elf(code: &[u8], data: &[u8], data_size: u64) -> Vec<u8> {
    let code_end = 176 + code.len() as u64;
    let data_off = code_end.div_ceil(4096) * 4096;
    let memsz = data_size.max(data.len() as u64).div_ceil(8) * 8;
    let mut f = b"\x7fELF\x02\x01\x01\x00".to_vec();
    f.extend_from_slice(&[0; 8]);
    for (v, n) in
        [(2u64, 2), (62, 2), (1, 4), (0x40_0000 + 176, 8), (64, 8), (0, 8), (0, 4), (64, 2), (56, 2), (2, 2), (0, 6)]
    {
        f.extend_from_slice(&v.to_le_bytes()[..n]);
    }
    for (flags, off, vaddr, filesz, memsz) in
        [(5u32, 0u64, 0x40_0000u64, code_end, code_end), (6, data_off, 0x1000_0000, data.len() as u64, memsz)]
    {
        f.extend_from_slice(&1u32.to_le_bytes());
        f.extend_from_slice(&flags.to_le_bytes());
        for v in [off, vaddr, vaddr, filesz, memsz, 4096] {
            f.extend_from_slice(&v.to_le_bytes());
        }
    }
    assert_eq!(f.len(), 176);
    f.extend_from_slice(code);
    f.resize(data_off as usize, 0);
    f.extend_from_slice(data);
    f
}

fn xorshift(x: &mut u64) -> u64 {
    *x ^= *x << 13;
    *x ^= *x >> 7;
    *x ^= *x << 17;
    *x
}

const INLINE: &[(&str, &str)] = &[
    ("none", "fn main() -> u64 { return 7; }\n"),
    ("hi", "var s: [u8; 16] = \"hi\";\nfn main() -> u64 { write(1, s, 0, 2); return 0; }\n"),
    (
        "mixed",
        "var a: [u8; 3] = \"abc\";\nvar z: [u64; 100];\nvar b: [u8; 10] = \"0123456789\";\nfn main() -> u64 { return 0; }\n",
    ),
    ("full", "var a: [u8; 5] = \"12345\";\nfn main() -> u64 { return a[4]; }\n"),
    ("big", "var z: [u8; 1000000];\nfn main() -> u64 { z[999999] = 1; return z[999999]; }\n"),
];

#[test]
fn tl0_elf_writer_matches_stage0_on_real_programs() {
    let w = writer();
    let r = root().join("src-tl");
    let mut exes = vec![
        build("lexer", &[&r.join("rt.tl"), &r.join("lex.tl"), &r.join("lexer.tl")]),
        build(
            "parse",
            &[
                &r.join("rt.tl"),
                &r.join("u256.tl"),
                &r.join("lex.tl"),
                &r.join("parse.tl"),
                &r.join("drivers/parse.tl"),
            ],
        ),
        w.clone(),
    ];
    for (name, src) in INLINE {
        exes.push(build_inline(name, src));
    }
    // The RW segment always starts with stage0's 8-byte call-depth counter,
    // so a program without initialized globals still has 8 data bytes.
    let mut saw_init = false;
    let mut saw_no_init = false;
    for exe in &exes {
        let orig = std::fs::read(exe).unwrap();
        let (code, data, data_size) = split(&orig);
        saw_init |= data.len() > 8;
        saw_no_init |= data.len() == 8;
        assert_eq!(expected_elf(&code, &data, data_size), orig, "{}: Rust restatement", exe.display());
        assert!(tl0_elf(&w, &code, &data, data_size) == orig, "{}: tl0 ELF differs from stage0's", exe.display());
    }
    assert!(saw_init && saw_no_init, "cover programs with and without initialized globals");
}

#[test]
fn tl0_elf_writer_matches_the_format_on_random_layouts() {
    let w = writer();
    let mut x = 0x9e37_79b9_7f4a_7c15u64;
    let mut cases: Vec<(usize, usize, u64)> = vec![
        (0, 0, 0),
        (0, 0, 8),
        (4096 - 176, 0, 8),
        (4096 - 176, 17, 3),
        (4096 - 175, 1, 0),
        (4096 - 177, 9, 100),
        (2 * 4096 - 176, 4096, 4096),
        (1, 100, 5),
        (5000, 0, 1 << 20),
    ];
    for _ in 0..40 {
        let c = (xorshift(&mut x) % 20000) as usize;
        let d = if xorshift(&mut x).is_multiple_of(4) { 0 } else { (xorshift(&mut x) % 9000) as usize };
        let s = xorshift(&mut x) % 20000;
        cases.push((c, d, s));
    }
    for (c, d, s) in cases {
        let code: Vec<u8> = (0..c).map(|_| xorshift(&mut x) as u8).collect();
        let data: Vec<u8> = (0..d).map(|_| xorshift(&mut x) as u8).collect();
        let want = expected_elf(&code, &data, s);
        assert!(tl0_elf(&w, &code, &data, s) == want, "code {c} data {d} data_size {s}");
    }
}

#[test]
fn tl0_written_elf_runs_like_the_original() {
    let w = writer();
    let r = root().join("src-tl");
    let lexer = build("lexer_run", &[&r.join("rt.tl"), &r.join("lex.tl"), &r.join("lexer.tl")]);
    let hi =
        build_inline("hi_run", "var s: [u8; 16] = \"hi\\n\";\nfn main() -> u64 { write(1, s, 0, 3); return 5; }\n");
    let input = std::fs::read(root().join("examples/tip20_core.tl")).unwrap();
    for (exe, stdin) in [(&lexer, &input[..]), (&lexer, &b"ledger x; \x01"[..]), (&hi, &b""[..])] {
        let orig = std::fs::read(exe).unwrap();
        let (code, data, data_size) = split(&orig);
        let copy = dir().join(format!("{}.tl0", exe.file_name().unwrap().to_string_lossy()));
        std::fs::write(&copy, tl0_elf(&w, &code, &data, data_size)).unwrap();
        std::fs::set_permissions(&copy, std::fs::Permissions::from_mode(0o755)).unwrap();
        let a = run(exe, stdin);
        let b = run(&copy, stdin);
        assert!(!a.1.is_empty(), "{}: original printed something", exe.display());
        assert_eq!(a, b, "{}: tl0-written copy behaves differently", exe.display());
    }
}

/// Runs `f` again while the executable is still open for writing in a
/// forked child of a parallel test (ETXTBSY), then unwraps.
fn busy<T>(mut f: impl FnMut() -> std::io::Result<T>) -> T {
    for _ in 0..400 {
        match f() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                std::thread::sleep(std::time::Duration::from_millis(5))
            }
            r => return r.unwrap(),
        }
    }
    panic!("executable stayed busy")
}

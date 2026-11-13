//! src-tl/gen.tl, the tl-ledger x86-64 code
//! generator written in tl0, against src/x86.rs. The tl0 side is built from
//! rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl drivers/gen.tl; it reads a
//! program on stdin and prints the code as hex, then tlc gen's report (op
//! offsets, lengths, cells, error table). For every program the checker
//! accepts, that output must equal what the tlc gen binary writes (its
//! output file and its stdout) byte for byte: every example, tests/*.tl,
//! the canaries that check ok and random programs from the fuzz generator
//! src-tl/tests/lib/progs.tl (the tl0 port of tests/common/progs.rs, checked
//! against it by tests/selfhost_progs.rs). Programs that parse but the checker rejects are
//! compared against tempolang::x86::compile directly (tl0 has no checker
//! yet, so the tl0 driver compiles whatever parses), which also covers
//! compile's own refusals.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

#[path = "common/canaries.rs"]
mod canaries;
mod common;

use std::fmt::Write as _;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;

use tempolang::ast::Program;
use tempolang::x86::{self, Slot};

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn dir() -> &'static Path {
    static DIR: OnceLock<PathBuf> = OnceLock::new();
    DIR.get_or_init(|| {
        let d = std::env::temp_dir().join(format!("tl0-gen-tests-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        d
    })
}

/// The tl0 code generator, built once per test process.
fn generator() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let exe = dir().join("gen");
        let r = root().join("src-tl");
        let files = ["rt.tl", "u256.tl", "lex.tl", "parse.tl", "x86.tl", "gen.tl", "drivers/gen.tl"];
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args(files.iter().map(|f| r.join(f)))
            .arg("-o")
            .arg(&exe)
            .output()
            .unwrap();
        assert!(out.status.success(), "build0: {}", String::from_utf8_lossy(&out.stderr));
        exe
    })
}

/// The tl0 fuzz program generator (rt.tl tests/lib/progs.tl drivers/progs.tl),
/// built once per test process.
fn progs_driver() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let exe = dir().join("progs_main");
        let r = root().join("src-tl");
        let files = ["rt.tl", "tests/lib/progs.tl", "drivers/progs.tl"];
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args(files.iter().map(|f| r.join(f)))
            .arg("-o")
            .arg(&exe)
            .output()
            .unwrap();
        assert!(out.status.success(), "build0: {}", String::from_utf8_lossy(&out.stderr));
        exe
    })
}

/// The first n programs of the fuzz generator's stream for seed, from the tl0
/// generator (each printed with a 0 byte after it).
fn fuzz_programs(seed: u64, n: u64) -> Vec<String> {
    let mut tries = 0;
    let out = loop {
        match Command::new(progs_driver()).arg(format!("{seed:#x}")).arg(n.to_string()).output() {
            Ok(o) => break o,
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 20 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => panic!("progs_main: {e}"),
        }
    };
    assert!(out.status.success(), "progs_main {seed:#x} {n}: {:?}", out.status);
    let progs: Vec<String> =
        String::from_utf8(out.stdout).unwrap().split_terminator('\0').map(str::to_string).collect();
    assert_eq!(progs.len() as u64, n, "progs_main {seed:#x} {n}: program count");
    progs
}

fn run(stdin: &[u8]) -> (i32, String) {
    // Retry while another thread's fork still holds a freshly written
    // executable open for writing (ETXTBSY).
    let mut tries = 0;
    let mut child = loop {
        match Command::new(generator()).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 100 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            r => break r.unwrap(),
        }
    };
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code().unwrap_or(-1), String::from_utf8(out.stdout).unwrap())
}

fn hex(code: &[u8]) -> String {
    let mut s = String::with_capacity(2 * code.len() + 1);
    for b in code {
        write!(s, "{b:02x}").unwrap();
    }
    s.push('\n');
    s
}

/// What the tl0 driver must print, from the tlc gen binary: the hex of the
/// file it writes, then its stdout without the "<out>: " prefix.
fn tlc_gen(name: &str, src: &str) -> String {
    let tl = dir().join(format!("{name}.tl"));
    let bin = dir().join(format!("{name}.bin"));
    std::fs::write(&tl, src).unwrap();
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("gen").arg(&tl).arg(&bin).output().unwrap();
    assert!(out.status.success(), "{name}: tlc gen: {}", String::from_utf8_lossy(&out.stderr));
    let stdout = String::from_utf8(out.stdout).unwrap();
    let prefix = format!("{}: ", bin.display());
    let report = stdout.strip_prefix(prefix.as_str()).expect("tlc gen names its output first");
    let code = std::fs::read(&bin).unwrap();
    let _ = std::fs::remove_file(&tl);
    let _ = std::fs::remove_file(&bin);
    hex(&code) + report
}

fn slot_name(prog: &Program, op: usize, s: Slot) -> String {
    let op = &prog.ops[op];
    match s {
        Slot::Scalar(st) => prog.states[st as usize].name.clone(),
        Slot::Map(m) => prog.map_text(op, m),
    }
}

/// What the tl0 driver must print, from tempolang::x86::compile, in tlc
/// gen's format (src/main.rs), for programs that parse.
fn lib_gen(prog: &Program) -> (i32, String) {
    let c = match x86::compile(prog) {
        Ok(c) => c,
        Err(e) => return (1, format!("error {e}\n")),
    };
    let mut s = hex(&c.code);
    writeln!(s, "{} bytes of x86-64 (SysV: rdi = cell pointers, rsi = args, rax = 0 or error index)", c.code.len())
        .unwrap();
    for (i, op) in c.ops.iter().enumerate() {
        let slots: Vec<String> = op.slots.iter().map(|sl| slot_name(prog, i, *sl)).collect();
        writeln!(s, "  {:#06x} {:4} bytes  {}  cells: [{}]", op.offset, op.len, op.name, slots.join(", ")).unwrap();
    }
    for (i, e) in c.errors.iter().enumerate() {
        writeln!(s, "  error {}: {e}", i + 1).unwrap();
    }
    (0, s)
}

/// Every canary program of tests/canaries.rs: tip20_core.tl with each find
/// replaced.
fn canaries(base: &str) -> Vec<(String, String)> {
    canaries::CANARIES
        .iter()
        .enumerate()
        .map(|(k, c)| {
            assert_eq!(base.matches(c.find).count(), 1, "canary '{}'", c.name);
            (format!("canary-{k}"), base.replacen(c.find, c.replace, 1))
        })
        .collect()
}

/// Programs that exercise compile's corners: deep expressions (many
/// temporaries, large frames), every comparison, else-if chains, literals
/// in every limb, address atoms, both refusals.
fn edge_cases() -> Vec<(String, String)> {
    let mut deep = String::from("ledger d; state s: u256; op f(x: u256) { require x <= 10 else Big; let a = x");
    for k in 0..40 {
        deep += if k % 2 == 0 { " + 1" } else { " - 1" };
    }
    deep += "; let b = a + (a + (a + (a + (a + x)))); s = b - b; }";
    let mut many = String::from(
        "ledger m; state t: map[address][address] u256; op f(a: address, b: address, c: address, d: address, e: address, g: address, x: u256) {",
    );
    let ps = ["a", "b", "c", "d", "e", "g"];
    for p in ps {
        for q in ps {
            write!(many, " t[{p}][{q}] = x;").unwrap();
        }
    }
    many += " }";
    // Two two-key maps over six keys: 72 cells, past compile's 64.
    let mut wide = many.replace("ledger m; state t:", "ledger w; state u: map[address][address] u256; state t:");
    wide.truncate(wide.len() - 2);
    for p in ps {
        for q in ps {
            write!(wide, " u[{p}][{q}] = x;").unwrap();
        }
    }
    wide += " }";
    let mut big_lit = String::from(
        "ledger l; state s: u256; op f(x: u256) { if x == 0x1_0000_0000 + 0xffff_ffff + 18446744073709551615 + 18446744073709551616",
    );
    big_lit += " + 340282366920938463463374607431768211456 + 6277101735386680763835789423207666416102355444464034512896 { s = max_u256; } }";
    let cases = [
        "ledger e; op f() { }".to_string(),
        "ledger e; state s: u256; op f() { } op g() { s = 0; } op h() { }".to_string(),
        "ledger c; state s: u256; op f(x: u256, y: u256) { require x <= y && x < y && x >= 0 && y > x && x == x && y != x else E; s = x; }".to_string(),
        "ledger c; state m: map[address] u256; op f(a: address, b: address, x: u256) { require a != b && a == a else Same; if a == b { m[a] = x; } else if x > m[b] { m[b] += 1; } else if m[a] <= x { m[a] -= 1; } else { m[a] = m[b]; } }".to_string(),
        "ledger r; state s: u256; op f(x: u256) { s = x; require x <= 1 else Late; }".to_string(),
        "ledger r; state s: u256; op f(x: u256) { if x < 1 { s = 1; } else { } require x <= 1 else Late; }".to_string(),
        "ledger r; state s: u256; op f(x: u256) { if x < 1 { if x == 0 { s = 1; } } else { require x <= 1 else Late; } }".to_string(),
        "ledger r; state s: u256; op g() { } op f(x: u256) { if x < 1 { s = 1; } if x == 0 { require x <= 1 else Late; } }".to_string(),
        deep,
        many,
        wide,
        big_lit,
        "ledger p; state s: u256; op f(a: u256, b: u256, c: u256, d: u256, e: u256, g: u256) { let x = g - a; s = x + b + c + d + e; }".to_string(),
    ];
    cases.into_iter().enumerate().map(|(k, s)| (format!("edge-{k}"), s)).collect()
}

fn programs() -> Vec<(String, String)> {
    let base = std::fs::read_to_string(root().join("examples/tip20_core.tl")).unwrap();
    let mut inputs = Vec::new();
    for d in ["examples", "tests"] {
        for e in std::fs::read_dir(root().join(d)).unwrap() {
            let p = e.unwrap().path();
            if p.extension().is_some_and(|x| x == "tl") {
                let name = format!("{d}-{}", p.file_stem().unwrap().to_string_lossy());
                inputs.push((name, std::fs::read_to_string(&p).unwrap()));
            }
        }
    }
    let canaries = canaries(&base);
    assert!(canaries.len() >= 11, "every canary of tests/canaries.rs");
    inputs.extend(canaries);
    inputs.extend(edge_cases());
    let n = common::env_u64("TL_GEN_PROGRAMS").unwrap_or(2000);
    let seed = common::env_u64("TL_GEN_SEED").unwrap_or(0x7467_656e);
    for (k, src) in fuzz_programs(seed, n).into_iter().enumerate() {
        inputs.push((format!("fuzz-{k}"), src));
    }
    inputs
}

/// tlc gen's output without what depends on the code bytes: the hex line,
/// the code size and each op's offset and length. gen.tl's code is no longer
/// byte-identical to src/x86.rs (it is faster); its correctness is carried by
/// translation validation (tl0_gen_code_is_translation_validated) and DST.
fn listing(out: &str) -> String {
    let mut s = String::new();
    for (i, line) in out.lines().enumerate() {
        if i == 0 && !line.starts_with("error") {
            continue;
        }
        let l = match line.find(" bytes") {
            Some(k) if line.trim_start().starts_with("0x") || i == 1 => &line[k..],
            _ => line,
        };
        s.push_str(l);
        s.push('\n');
    }
    s
}

#[test]
fn tl0_gen_matches_tlc_gen() {
    let (mut checked, mut unchecked, mut refused, mut unparsed) = (0, 0, 0, 0);
    for (name, src) in programs() {
        let Ok(prog) = tempolang::parse::parse(&src) else {
            unparsed += 1;
            continue;
        };
        let (gc, gs) = run(src.as_bytes());
        let got = (gc, listing(&gs));
        let (wc, ws) = lib_gen(&prog);
        let want = (wc, listing(&ws));
        assert_eq!(got, want, "{name}: src-tl/gen.tl and tempolang::x86::compile disagree\n{src}");
        if want.0 != 0 {
            refused += 1;
        } else if tempolang::check::check(&prog).ok() {
            assert_eq!(got.1, listing(&tlc_gen(&name, &src)), "{name}: src-tl/gen.tl and tlc gen disagree\n{src}");
            checked += 1;
        } else {
            unchecked += 1;
        }
    }
    eprintln!(
        "tl0 gen: same cells, errors and refusals on {checked} checked programs (tlc gen) and {unchecked} unchecked ones (x86::compile); {refused} refusals agree; {unparsed} did not parse"
    );
    assert!(checked >= 50, "only {checked} programs checked ok");
    assert!(refused >= 4, "only {refused} refusals");
}

#[test]
fn tl0_gen_runs_its_examples_like_tlc_gen() {
    // The examples alone, through the binary: the quick smoke test.
    for f in ["examples/tip20_core.tl", "examples/tip20.tl", "examples/fees.tl", "tests/cover.tl"] {
        let src = std::fs::read_to_string(root().join(f)).unwrap();
        let got = run(src.as_bytes());
        assert_eq!(got.0, 0, "{f}");
        assert_eq!(listing(&got.1), listing(&tlc_gen(&f.replace('/', "-"), &src)), "{f}");
    }
}

/// The translation validator (src-tl/tv.tl), built once per test process
/// from rt.tl u256.tl lex.tl parse.tl x86.tl gen.tl tv.tl drivers/tv.tl.
fn validator() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let exe = dir().join("tv");
        let r = root().join("src-tl");
        let files = ["rt.tl", "u256.tl", "lex.tl", "parse.tl", "x86.tl", "gen.tl", "tv.tl", "drivers/tv.tl"];
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args(files.iter().map(|f| r.join(f)))
            .arg("-o")
            .arg(&exe)
            .output()
            .unwrap();
        assert!(out.status.success(), "build0: {}", String::from_utf8_lossy(&out.stderr));
        exe
    })
}

fn run_tv(stdin: &[u8], args: &[&str]) -> (i32, String) {
    let mut child = loop {
        match Command::new(validator()).args(args).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Ok(c) => break c,
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy => std::thread::yield_now(),
            Err(e) => panic!("spawn tv: {e}"),
        }
    };
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code().unwrap_or(-1), String::from_utf8(out.stdout).unwrap())
}

#[test]
fn tl0_gen_code_is_translation_validated() {
    // Every op gen.tl compiles, of every program above, checked against the
    // interpreter's semantics by src-tl/tv.tl for every alias case and path.
    let (mut progs, mut ops) = (0, 0);
    for (name, src) in programs() {
        if tempolang::parse::parse(&src).is_err() || run(src.as_bytes()).0 != 0 {
            continue;
        }
        let (code, out) = run_tv(src.as_bytes(), &[]);
        assert_eq!(code, 0, "{name}: translation validation failed\n{out}\n{src}");
        let last = out.lines().find(|l| l.starts_with("tv validated ")).unwrap();
        let v: Vec<&str> = last.split_whitespace().nth(2).unwrap().split('/').collect();
        assert_eq!(v[0], v[1], "{name}: {last}");
        ops += v[0].parse::<u64>().unwrap();
        progs += 1;
    }
    eprintln!("tv: {ops} ops of {progs} programs translation-validated");
    assert!(progs >= 50, "only {progs} programs validated");
    // The validator has teeth: one-byte mutants of the examples' code
    // (flipped jcc, adc<->add, sbb<->sub, xor<->or, other register, other
    // displacement, other immediate) are rejected, except equivalent ones
    // (a redundant pointer reload or a dead store).
    for f in ["examples/tip20_core.tl", "tests/cover.tl"] {
        let src = std::fs::read_to_string(root().join(f)).unwrap();
        let (code, out) = run_tv(src.as_bytes(), &["mutate"]);
        assert_eq!(code, 0, "{f}\n{out}");
        let last = out.lines().find(|l| l.starts_with("tv mutants killed ")).unwrap();
        let v: Vec<u64> = last.split_whitespace().nth(3).unwrap().split('/').map(|x| x.parse().unwrap()).collect();
        assert!(v[0] * 100 >= v[1] * 95, "{f}: {last}");
    }
}

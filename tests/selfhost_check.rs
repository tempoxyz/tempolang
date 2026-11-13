//! src-tl/check.tl, the tl-ledger checker
//! written in tl0, against src/check.rs. Both print the canonical checker
//! output for a program read on stdin:
//!
//! - a parse error: "error <kind> <line>\n", exit code 1;
//! - otherwise exit code 0, one "diag <kind> <line> <op>|<invariant>|<aliasing>|<path>\n"
//!   per diagnostic in order, then "stats <ops> <alias_cases> <paths> <obligations>\n".
//!
//! The programs: examples/*.tl, tests/*.tl, every mutation canary of
//! tests/canaries.rs and tests/canaries_more.rs (and the blind spots), and
//! every examples/tip20.tl canary (tests/common/canaries.rs TIP20_*), and
//! fuzz programs from tests/fuzz_checker.rs's generator (SELFHOST_CHECK_FUZZ
//! programs, 400 by default, from a fixed seed).
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::OnceLock;

#[path = "common/canaries.rs"]
mod canaries;
#[path = "common/fees_canaries.rs"]
mod fees_canaries;
#[path = "common/fuzzgen.rs"]
mod fuzzgen;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

/// The tl0 checker, built once per test process.
fn checker() -> &'static Result<PathBuf, String> {
    static EXE: OnceLock<Result<PathBuf, String>> = OnceLock::new();
    EXE.get_or_init(|| {
        let dir = std::env::temp_dir().join(format!("tl0-check-tests-{}", std::process::id()));
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let exe = dir.join("check");
        let r = root().join("src-tl");
        let files = ["rt.tl", "u256.tl", "lex.tl", "parse.tl", "num.tl", "prover.tl", "check.tl", "drivers/check.tl"];
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args(files.iter().map(|f| r.join(f)))
            .arg("-o")
            .arg(&exe)
            .output()
            .map_err(|e| e.to_string())?;
        if !out.status.success() {
            return Err(format!("tlc build0 of the tl0 checker failed:\n{}", String::from_utf8_lossy(&out.stderr)));
        }
        Ok(exe)
    })
}

/// Spawn a freshly written executable, retrying while the kernel still
/// considers it open for writing (ETXTBSY).
fn spawn(exe: &Path) -> Child {
    let mut tries = 0;
    loop {
        match Command::new(exe).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Ok(c) => return c,
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 20 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => panic!("spawn {}: {e}", exe.display()),
        }
    }
}

fn run(exe: &Path, stdin: &[u8]) -> (i32, String) {
    let mut child = spawn(exe);
    let mut pipe = child.stdin.take().unwrap();
    let input = stdin.to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&input);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code().unwrap_or(-1), String::from_utf8_lossy(&out.stdout).into_owned())
}

/// What the tl0 checker must print for src, and its exit code.
fn rust_check(src: &str) -> (i32, String) {
    let prog = match tempolang::parse::parse(src) {
        Ok(p) => p,
        Err(d) => return (1, format!("error {} {}\n", d.kind.name(), d.line)),
    };
    let res = tempolang::check::check(&prog);
    let mut out = String::new();
    for d in &res.diags {
        out += &format!("diag {} {} {}|{}|{}|{}\n", d.kind.name(), d.line, d.op, d.invariant, d.aliasing, d.path);
    }
    let s = res.stats;
    out += &format!("stats {} {} {} {}\n", s.ops, s.alias_cases, s.paths, s.obligations);
    (0, out)
}

/// Every program the two checkers are compared on, with a label.
fn programs() -> Vec<(String, String)> {
    let base = std::fs::read_to_string(root().join("examples/tip20_core.tl")).unwrap();
    let mut out: Vec<(String, String)> = Vec::new();
    for d in ["examples", "tests"] {
        let mut files: Vec<PathBuf> = std::fs::read_dir(root().join(d))
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|x| x == "tl"))
            // fees.tl and its canaries run on threads (tl0_checker_matches_the_rust_checker_on_fees).
            .filter(|p| !p.ends_with("examples/fees.tl"))
            .collect();
        files.sort();
        for p in files {
            out.push((
                format!("{d}/{}", p.file_name().unwrap().to_string_lossy()),
                std::fs::read_to_string(&p).unwrap(),
            ));
        }
    }
    let mut mutate = |label: String, find: &str, replace: &str| {
        assert_eq!(base.matches(find).count(), 1, "{label} must match once");
        out.push((label, base.replacen(find, replace, 1)));
    };
    for c in canaries::CANARIES {
        mutate(format!("canary: {}", c.name), c.find, c.replace);
    }
    for &(name, find, replace, ..) in canaries::MORE_CANARIES {
        mutate(format!("canary: {name}"), find, replace);
    }
    for &(name, find, replace) in canaries::BLIND_SPOTS {
        mutate(format!("blind spot: {name}"), find, replace);
    }
    let tip20 = std::fs::read_to_string(root().join("examples/tip20.tl")).unwrap();
    let mut mutate20 = |label: String, find: &str, replace: &str| {
        assert_eq!(tip20.matches(find).count(), 1, "{label} must match once");
        out.push((label, tip20.replacen(find, replace, 1)));
    };
    for c in canaries::TIP20_CANARIES {
        mutate20(format!("tip20 canary: {}", c.name), c.find, c.replace);
    }
    for &(name, find, replace, _) in canaries::TIP20_PARSE_CANARIES {
        mutate20(format!("tip20 parse canary: {name}"), find, replace);
    }
    let n = std::env::var("SELFHOST_CHECK_FUZZ").ok().map_or(400, |v| v.trim().parse().expect("SELFHOST_CHECK_FUZZ"));
    let seed = 0x5e1f_c4ec_u64;
    let mut r = fuzzgen::Rng(seed);
    for k in 0..n {
        out.push((format!("fuzz #{k} (seed {seed:#x})"), fuzzgen::gen_program(&mut r)));
    }
    out
}

/// The first line where two outputs differ, for a concise report.
fn first_diff(want: &str, got: &str) -> String {
    let (w, g): (Vec<&str>, Vec<&str>) = (want.lines().collect(), got.lines().collect());
    for i in 0..w.len().max(g.len()) {
        let (a, b) = (w.get(i).copied().unwrap_or("<eof>"), g.get(i).copied().unwrap_or("<eof>"));
        if a != b {
            return format!("line {}: expected '{a}', got '{b}'", i + 1);
        }
    }
    "outputs equal; exit codes differ".to_string()
}

/// Compare every program; returns (matched, total). Mismatches are printed.
fn compare(exe: &Path) -> (usize, usize, Vec<String>) {
    let progs = programs();
    let mut bad = Vec::new();
    for (name, src) in &progs {
        let want = rust_check(src);
        let got = run(exe, src.as_bytes());
        if got != want {
            bad.push(format!(
                "MISMATCH {name}: {}\n--- program\n{src}\n--- expected (exit {})\n{}--- got (exit {})\n{}",
                first_diff(&want.1, &got.1),
                want.0,
                want.1,
                got.0,
                got.1
            ));
        }
    }
    (progs.len() - bad.len(), progs.len(), bad)
}

#[test]
fn tl0_checker_matches_the_rust_checker() {
    let exe = match checker() {
        Ok(e) => e,
        Err(e) => panic!("{e}"),
    };
    let (matched, total, bad) = compare(exe);
    for b in &bad {
        eprintln!("{b}");
    }
    eprintln!("checker programs matched: {matched} of {total}");
    assert!(bad.is_empty(), "{} of {total} programs differ", bad.len());
}

/// examples/fees.tl and every canary of tests/fees.rs: each check
/// discharges thousands of obligations, so they run on threads.
#[test]
fn tl0_checker_matches_the_rust_checker_on_fees() {
    let exe = match checker() {
        Ok(e) => e,
        Err(e) => panic!("{e}"),
    };
    let fees = std::fs::read_to_string(root().join("examples/fees.tl")).unwrap();
    let mut progs: Vec<(String, String)> = vec![("examples/fees.tl".to_string(), fees.clone())];
    for c in fees_canaries::CANARIES {
        assert_eq!(fees.matches(c.find).count(), 1, "{} must match once", c.name);
        progs.push((format!("fees canary: {}", c.name), fees.replacen(c.find, c.replace, 1)));
    }
    for &(name, find, replace, _) in fees_canaries::PARSE_CANARIES {
        assert_eq!(fees.matches(find).count(), 1, "{name} must match once");
        progs.push((format!("fees parse canary: {name}"), fees.replacen(find, replace, 1)));
    }
    assert_eq!(progs.len(), 28, "fees.tl and its 27 canaries");
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(progs.len());
    let next = std::sync::atomic::AtomicUsize::new(0);
    let bad: Vec<String> = std::thread::scope(|s| {
        let hs: Vec<_> = (0..threads)
            .map(|_| {
                s.spawn(|| {
                    let mut bad = Vec::new();
                    loop {
                        let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                        let Some((name, src)) = progs.get(i) else { break };
                        let want = rust_check(src);
                        let got = run(exe, src.as_bytes());
                        if got != want {
                            bad.push(format!(
                                "MISMATCH {name}: {}\n--- expected (exit {})\n{}--- got (exit {})\n{}",
                                first_diff(&want.1, &got.1),
                                want.0,
                                want.1,
                                got.0,
                                got.1
                            ));
                        }
                    }
                    bad
                })
            })
            .collect();
        hs.into_iter().flat_map(|h| h.join().unwrap()).collect()
    });
    for b in &bad {
        eprintln!("{b}");
    }
    assert!(bad.is_empty(), "{} of {} fees programs differ", bad.len(), progs.len());
    // fees.tl itself is accepted with tests/fees.rs's counts.
    assert_eq!(rust_check(&fees), (0, "stats 8 235 339 4388\n".to_string()));
}

#[test]
fn rust_side_canonical_output() {
    let src = "ledger x; state t: u256; invariant i: t >= 1;\nop f(v: u256) { t = v; }";
    let (code, out) = rust_check(src);
    assert_eq!(code, 0);
    let lines: Vec<&str> = out.lines().collect();
    assert_eq!(lines[0], "diag genesis 1 |i||");
    assert!(lines.last().unwrap().starts_with("stats 1 "), "{out}");
    assert_eq!(rust_check("ledger x; state t: u256; invariant i: t != 0;"), (1, "error syntax 1\n".to_string()));
    // tip20_core is accepted with the counts tests/canaries.rs pins.
    let tip20 = std::fs::read_to_string(root().join("examples/tip20_core.tl")).unwrap();
    assert_eq!(rust_check(&tip20), (0, "stats 6 12 17 69\n".to_string()));
    // A canary: one diagnostic with op, invariant and alias case.
    let c = &canaries::CANARIES[2];
    let (code, out) = rust_check(&tip20.replacen(c.find, c.replace, 1));
    assert_eq!(code, 0);
    assert!(out.starts_with("diag conservation 46 transfer|conserve|from == to|\nstats 6 "), "{out}");
}

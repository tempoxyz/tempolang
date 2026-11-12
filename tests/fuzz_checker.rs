//! Random tl-ledger programs against the checker, with the interpreter as
//! the oracle: a thin runner for the tl0 fuzzer src-tl/tests/fuzz_checker.tl
//! (generator src-tl/tests/lib/fc_gen.tl, a port of tests/common/fuzzgen.rs).
//!
//! The driver generates each program (SplitMix64, the draws of fuzzgen.rs),
//! checks it with check.tl, linked into the driver and run in a forked child per
//! program, and for every operation the checker accepts runs the tl0
//! interpreter from many random and extreme states that satisfy the
//! invariants: a fault or broken invariant is a wrong "ok" and fails the run.
//! Operations rejected for a semantic reason (overflow, underflow,
//! invariant, conservation) get the same search, and those without a
//! counterexample are reported as over-rejection (an upper bound).
//!
//! TL_FUZZ_SEED and TL_FUZZ_PROGRAMS replay and scale it (passed as argv).
//! For the seeds and sizes the Rust implementation was run with, the counts
//! must equal its counts. TL_FUZZ_GEN_SEEDS sets how many seeds the
//! (temporary) generator differential compares with fuzzgen.rs.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::OnceLock;
use tempolang::check::check;
use tempolang::diag::Kind;
use tempolang::parse::parse;

#[path = "common/fuzzgen.rs"]
mod fuzzgen;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn env_u64(name: &str) -> Option<u64> {
    let v = std::env::var(name).ok()?;
    let v = v.trim();
    match v.strip_prefix("0x") {
        Some(h) => u64::from_str_radix(h, 16).ok(),
        None => v.parse().ok(),
    }
}

fn build0(exe: &Path, files: &[&str]) -> Result<(), String> {
    let r = root().join("src-tl");
    let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
        .arg("build0")
        .args(files.iter().map(|f| r.join(f)))
        .arg("-o")
        .arg(exe)
        .output()
        .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err(format!("tlc build0 {} failed:\n{}", exe.display(), String::from_utf8_lossy(&out.stderr)));
    }
    Ok(())
}

/// The fuzz driver (src-tl/tests/fuzz_checker.files, check.tl linked in),
/// built once per test process.
fn exe() -> &'static Result<PathBuf, String> {
    static EXE: OnceLock<Result<PathBuf, String>> = OnceLock::new();
    EXE.get_or_init(|| {
        let dir = std::env::temp_dir().join(format!("tl0-fuzz-checker-{}", std::process::id()));
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let fc = dir.join("fuzz_checker");
        let list =
            std::fs::read_to_string(root().join("src-tl/tests/fuzz_checker.files")).map_err(|e| e.to_string())?;
        build0(&fc, &list.split_whitespace().collect::<Vec<_>>())?;
        Ok(fc)
    })
}

/// Run a freshly written executable, retrying while the kernel still
/// considers it open for writing (ETXTBSY).
fn run(exe: &Path, args: &[String]) -> Output {
    let mut tries = 0;
    loop {
        match Command::new(exe).args(args).output() {
            Ok(o) => return o,
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 20 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => panic!("run {}: {e}", exe.display()),
        }
    }
}

/// The Rust implementation's counts (the fuzz_checker.rs this replaced) for
/// (seed, programs): accepted_whole, accepted_ops, calls, semantic,
/// justified, other.
const RUST_COUNTS: [(u64, u64, [u64; 6]); 3] = [
    (0x5eed_c4ec, 3000, [400, 1609, 337371, 4321, 2566, 0]),
    (0x5eed_c4ec, 300, [53, 165, 33501, 411, 251, 0]),
    (0x5eed_c4ec, 30, [4, 18, 3215, 40, 22, 0]),
];

#[test]
fn checker_accepts_only_what_the_interpreter_confirms() {
    let fc = exe().as_ref().unwrap_or_else(|e| panic!("{e}"));
    let seed = env_u64("TL_FUZZ_SEED").unwrap_or(0x5eed_c4ec);
    let programs = env_u64("TL_FUZZ_PROGRAMS").unwrap_or(3000);
    let tip20 = root().join("examples/tip20_core.tl");
    let args =
        ["run".to_string(), "-".to_string(), tip20.display().to_string(), seed.to_string(), programs.to_string()];
    let out = run(fc, &args);
    let stdout = String::from_utf8_lossy(&out.stdout);
    eprint!("{stdout}");
    assert_eq!(out.status.code(), Some(0), "the tl0 fuzzer failed (exit {:?})", out.status);
    let line = stdout.lines().find(|l| l.starts_with("counts ")).expect("a counts line");
    let count = |k: &str| -> u64 {
        line.split_whitespace()
            .find_map(|f| f.strip_prefix(k).and_then(|v| v.strip_prefix('=')))
            .unwrap_or_else(|| panic!("no {k} in {line}"))
            .parse()
            .unwrap()
    };
    assert_eq!(count("programs"), programs);
    for k in ["unparsable", "wrong", "crashes", "genesis"] {
        assert_eq!(count(k), 0, "{k}");
    }
    assert_eq!(count("over"), count("semantic") - count("justified"));
    if let Some((_, _, want)) = RUST_COUNTS.iter().find(|(s, p, _)| *s == seed && *p == programs) {
        let got = ["accepted_whole", "accepted_ops", "calls", "semantic", "justified", "other"].map(count);
        assert_eq!(&got, want, "counts differ from the Rust implementation's");
    }
}

/// Temporary differential: the tl0 generator's program text equals
/// fuzzgen.rs's, byte for byte, for the first TL_FUZZ_GEN_SEEDS seeds and as
/// many from the default seed on.
#[test]
fn tl0_generator_matches_fuzzgen() {
    let fc = exe().as_ref().unwrap_or_else(|e| panic!("{e}"));
    let n = env_u64("TL_FUZZ_GEN_SEEDS").unwrap_or(1000);
    for base in [0u64, 0x5eed_c4ec] {
        let out = run(fc, &["gen".to_string(), base.to_string(), n.to_string()]);
        assert_eq!(out.status.code(), Some(0), "fuzz_checker gen failed: {:?}", out.status);
        let text = String::from_utf8(out.stdout).unwrap();
        let progs: Vec<&str> = text.split('\0').collect();
        assert_eq!(progs.len() as u64, n + 1, "one program per seed");
        for (i, got) in progs.iter().take(n as usize).enumerate() {
            let seed = base + i as u64;
            let want = fuzzgen::gen_program(&mut fuzzgen::Rng(seed));
            assert_eq!(*got, want, "seed {seed}");
        }
    }
}

/// Regression: a later atom of a conjunction runs only when the earlier ones
/// held, so its overflow obligation may assume them (as the interpreter and
/// native code short-circuit). Before the fix this was rejected as a
/// possible overflow of s + x although x <= m[p] <= s <= max_u128.
#[test]
fn conjunction_atoms_assume_the_atoms_before_them() {
    let src = "ledger t; state m: map[address] u256; state s: u256; state c: u256;
        invariant cap: c <= max_u128; invariant b: s <= c; invariant k: sum(m) == s;
        op f(p: address, x: u256) { require x <= m[p] && s + x > x else E; m[p] -= x; s -= x; }";
    let res = check(&parse(src).unwrap());
    assert!(res.ok(), "{:?}", res.diags);
    // The assumption is scoped: without the first atom it is rejected, and
    // the facts from a failed branch do not leak into the else branch.
    let bad = src.replace("x <= m[p] && s + x > x", "s + x > x && x <= m[p]");
    let res = check(&parse(&bad).unwrap());
    assert_eq!(res.diags.len(), 1);
    assert_eq!(res.diags[0].kind, Kind::Overflow);
    let leak = "ledger t; state m: map[address] u256; state s: u256; invariant k: sum(m) == s;
        op f(p: address, x: u256, y: u256) { if x <= m[p] && y > 0 { m[p] -= x; s -= x; } else { m[p] -= x; s -= x; } }";
    let res = check(&parse(leak).unwrap());
    assert_eq!(res.diags.len(), 1, "{:?}", res.diags);
    assert_eq!(res.diags[0].kind, Kind::Underflow);
    assert!(res.diags[0].path.contains("else"));
    // Atoms after a statically false address atom never run.
    let dead = "ledger t; state s: u256;
        op f(p: address, q: address, x: u256) { require p != q && s + x > 0 else E; s = x; }";
    let res = check(&parse(dead).unwrap());
    assert_eq!(res.diags.len(), 1, "only p != q evaluates s + x: {:?}", res.diags);
    assert!(res.diags[0].aliasing.contains("p != q"));
}

//! Property tests for the prover against brute force, run in tl0: the
//! driver src-tl/tests/prover_props.tl (built from rt.tl u256.tl num.tl
//! prover.tl tests/prover_props.tl) holds the generators, the brute-force
//! oracle and the pass criteria; this runner builds it once, runs it and
//! checks its exit code and per-property counts.
//!
//! The prover may answer "not proved" whenever it likes, but it must never
//! claim something false: infeasible(rows) must be false whenever an integer
//! point satisfies every row, and prove_nonneg(facts, goal) must be false
//! whenever an integer point satisfies the facts with goal < 0. The random
//! systems are boxed, so brute force enumerates all their integer points,
//! and are rechecked after scaling rows by huge constants and shifting
//! variables by ~2^255. TL_PROVER_SEEDS sets the number of random cases per
//! property (20000 by default); at the default, the driver's counts of
//! feasible, infeasible and proved systems must equal those the Rust version
//! of this test reported, which pins the same random streams.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::OnceLock;

use tempolang::num::I512;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

/// The tl0 property driver, built once per test process.
fn driver() -> &'static Result<PathBuf, String> {
    static EXE: OnceLock<Result<PathBuf, String>> = OnceLock::new();
    EXE.get_or_init(|| {
        let dir = std::env::temp_dir().join(format!("tl0-prover-props-{}", std::process::id()));
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let exe = dir.join("prover_props");
        let r = root().join("src-tl");
        let list = std::fs::read_to_string(r.join("tests/prover_props.files")).map_err(|e| e.to_string())?;
        let files: Vec<&str> = list.split_whitespace().collect();
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args(files.iter().map(|f| r.join(f)))
            .arg("-o")
            .arg(&exe)
            .output()
            .map_err(|e| e.to_string())?;
        if !out.status.success() {
            return Err(format!(
                "tlc build0 of the prover properties failed:\n{}",
                String::from_utf8_lossy(&out.stderr)
            ));
        }
        Ok(exe)
    })
}

/// Run a freshly written executable, retrying while the kernel still
/// considers it open for writing (ETXTBSY).
fn run(exe: &Path, args: &[String]) -> (i32, String) {
    let mut tries = 0;
    loop {
        match Command::new(exe).args(args).output() {
            Ok(o) => return (o.status.code().unwrap_or(-1), String::from_utf8_lossy(&o.stdout).into_owned()),
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 20 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => panic!("spawn {}: {e}", exe.display()),
        }
    }
}

/// The rest of the line starting with prefix.
fn field<'a>(out: &'a str, prefix: &str) -> &'a str {
    out.lines().find_map(|l| l.strip_prefix(prefix)).unwrap_or_else(|| panic!("no {prefix:?} line in:\n{out}"))
}

#[test]
fn prover_properties_hold_in_tl0() {
    let exe = driver().as_ref().unwrap();
    let env = std::env::var("TL_PROVER_SEEDS").ok().and_then(|v| v.parse::<u64>().ok());
    let seeds = env.unwrap_or(20000);
    let (code, out) = run(exe, &[seeds.to_string()]);
    eprint!("{out}");
    assert_eq!(code, 0, "prover properties failed:\n{out}");
    let props = [
        ("infeasible_never_claims_a_feasible_system_is_infeasible", seeds),
        ("prove_nonneg_never_proves_a_false_goal", seeds),
        ("u256_edges_are_neither_overclaimed_nor_off_by_one", 7),
        ("overflow_during_elimination_never_proves", 1),
        ("i_minus_one_is_from_i64_minus_one", 5),
    ];
    for (name, n) in props {
        assert_eq!(field(&out, &format!("prop {name}: ")), format!("{n}/{n}"), "{name}");
    }
    assert_eq!(out.lines().filter(|l| l.starts_with("prop ")).count(), props.len(), "{out}");
    if env.is_none() {
        // Feasible, infeasible, proved; then valid, proved: tests/prover_props.rs's
        // Rust implementation printed these for 20000 cases.
        assert_eq!(field(&out, "stats infeasible_never_claims_a_feasible_system_is_infeasible: "), "11300 8700 8687");
        assert_eq!(field(&out, "stats prove_nonneg_never_proves_a_false_goal: "), "6791 6780");
    }
    // num.tl's i_minus_one against tempolang's I512::from_i64(-1).
    let limbs: Vec<u64> = field(&out, "limbs i_minus_one: ").split(' ').map(|v| v.parse().unwrap()).collect();
    assert_eq!(limbs, I512::from_i64(-1).0.to_vec());
}

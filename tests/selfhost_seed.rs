//! The bootstrap seed (docs/SELFHOST.md, rungs 11 and 12). After the
//! stage1 == stage2 fixed point, src/ holds no Rust: tlc is rebuilt from a
//! committed seed, seed/tlc (the stage1 ELF), and this test is the CI
//! check that the seed reproduces itself byte for byte from src-tl/:
//! seed/tlc build0 $(cat seed/FILES) -o stage2 must equal seed/tlc.
//!
//! Until the seed exists, it pins the property the seed rests on: stage0's
//! output depends only on the source bytes (not on the output path, the
//! working directory or how the inputs are named), so a rebuild anywhere is
//! comparable byte for byte. This file is transitional Rust and moves to the
//! seed's CI script when Rust reaches 0 lines.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::path::{Path, PathBuf};
use std::process::Command;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn dir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tl0-seed-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// The src-tl programs and their files, in build order.
const PROGRAMS: &[(&str, &[&str])] = &[
    ("parse", &["rt.tl", "u256.tl", "lex.tl", "parse.tl", "drivers/parse.tl"]),
    ("check", &["rt.tl", "u256.tl", "lex.tl", "parse.tl", "num.tl", "prover.tl", "check.tl", "drivers/check.tl"]),
    ("gen", &["rt.tl", "u256.tl", "lex.tl", "parse.tl", "x86.tl", "gen.tl", "drivers/gen.tl"]),
];

fn build(tlc: &Path, cwd: &Path, files: &[PathBuf], out: &Path) -> Vec<u8> {
    let o = Command::new(tlc).current_dir(cwd).arg("build0").args(files).arg("-o").arg(out).output().unwrap();
    assert!(o.status.success(), "build0: {}", String::from_utf8_lossy(&o.stderr));
    std::fs::read(out).unwrap()
}

#[test]
fn stage0_output_depends_only_on_the_source() {
    let tlc = Path::new(env!("CARGO_BIN_EXE_tlc"));
    let src = root().join("src-tl");
    let d = dir();
    for (name, files) in PROGRAMS {
        // Absolute paths from the temp dir, and relative paths from src-tl.
        let abs: Vec<PathBuf> = files.iter().map(|f| src.join(f)).collect();
        let rel: Vec<PathBuf> = files.iter().map(PathBuf::from).collect();
        let a = build(tlc, &d, &abs, &d.join(format!("{name}-a")));
        let sub = d.join(format!("{name}-dir"));
        std::fs::create_dir_all(&sub).unwrap();
        let b = build(tlc, &src, &rel, &sub.join("out"));
        assert!(a == b, "{name}: stage0 output depends on paths or cwd");
        // A copy of the sources elsewhere builds the same bytes.
        let copy = d.join(format!("{name}-src"));
        std::fs::create_dir_all(copy.join("drivers")).unwrap();
        for f in *files {
            std::fs::copy(src.join(f), copy.join(f)).unwrap();
        }
        let c = build(tlc, &copy, &rel, &d.join(format!("{name}-c")));
        assert!(a == c, "{name}: stage0 output depends on where the sources live");
    }
}

#[test]
fn seed_rebuilds_itself() {
    let seed = root().join("seed/tlc");
    if !seed.exists() {
        // Before rung 12 there is no seed; the fixed-point lane commits it
        // with seed/FILES (the src-tl files of tlc.tl, in order).
        assert!(!root().join("seed/FILES").exists(), "seed/FILES without seed/tlc");
        return;
    }
    let list = std::fs::read_to_string(root().join("seed/FILES")).unwrap();
    let files: Vec<PathBuf> = list.split_whitespace().map(|f| root().join("src-tl").join(f)).collect();
    let d = dir();
    let stage2 = build(&seed, &d, &files, &d.join("stage2"));
    let committed = std::fs::read(&seed).unwrap();
    assert!(stage2 == committed, "seed/tlc does not rebuild itself from src-tl/ byte for byte");
}

//! A temporary differential harness for src-tl/tests/lib/progs.tl, the tl0 port
//! of the fuzz generator tests/common/progs.rs: the tl0 driver
//! (src-tl/drivers/progs.tl, built from rt.tl tests/lib/progs.tl
//! drivers/progs.tl) prints the programs of Rng(SEED)'s stream, each
//! followed by a 0 byte, and they must equal gen_program's byte for byte.
//! It goes when progs.rs does.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

mod common;

use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::OnceLock;

use common::Rng;
use common::progs::gen_program;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

/// The tl0 generator driver, built once per test process.
fn driver() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let dir = std::env::temp_dir().join(format!("tl0-progs-tests-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let exe = dir.join("progs_main");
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

/// Run a freshly written executable, retrying while the kernel still
/// considers it open for writing (ETXTBSY).
fn output(exe: &Path, args: &[String]) -> Output {
    let mut tries = 0;
    loop {
        match Command::new(exe).args(args).output() {
            Ok(o) => return o,
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 20 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => panic!("spawn {}: {e}", exe.display()),
        }
    }
}

/// The first n programs of Rng(seed)'s stream from the tl0 driver.
fn tl0_programs(seed: u64, n: usize) -> Vec<String> {
    let out = output(driver(), &[format!("{seed:#x}"), n.to_string()]);
    assert!(out.status.success(), "progs_main {seed:#x} {n}: {:?}", out.status);
    let text = String::from_utf8(out.stdout).unwrap();
    text.split_terminator('\0').map(str::to_string).collect()
}

fn compare(seed: u64, n: usize) {
    let got = tl0_programs(seed, n);
    assert_eq!(got.len(), n, "seed {seed:#x}: program count");
    let mut r = Rng(seed);
    for (k, g) in got.iter().enumerate() {
        let want = gen_program(&mut r);
        assert_eq!(
            *g, want,
            "seed {seed:#x}, program {k}: src-tl/tests/lib/progs.tl and tests/common/progs.rs disagree"
        );
    }
}

/// The stream tests/selfhost_gen.rs draws its 2000 fuzz programs from.
#[test]
fn tl0_progs_match_progs_rs_on_selfhost_gen_stream() {
    let n = common::env_u64("TL_PROGS_PROGRAMS").unwrap_or(2000) as usize;
    compare(0x7467_656e, n);
}

/// 2000 more seeds, the first few programs of each, edge seeds included.
#[test]
fn tl0_progs_match_progs_rs_across_seeds() {
    let mut seeds = vec![0, 1, 2, u64::MAX, u64::MAX - 1, 1 << 63, 0x9e37_79b9_7f4a_7c15];
    let mut r = Rng(0x7072_6f67);
    while seeds.len() < 2000 {
        seeds.push(r.next());
    }
    let mut programs = 0;
    for (i, s) in seeds.iter().enumerate() {
        let n = if i < 40 { 25 } else { 1 };
        compare(*s, n);
        programs += n;
    }
    eprintln!("tl0 progs: byte-identical on {programs} programs over {} seeds", seeds.len());
}

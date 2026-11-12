//! Builds and runs src-tl/tests/canaries.tl, the tl0 canary runner, for
//! tests/canaries.rs and tests/canaries_more.rs: once per test process, at
//! a path with the process id in it.
#![allow(dead_code)]

use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::OnceLock;

pub fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn build(name: &str) -> Result<PathBuf, String> {
    let dir = std::env::temp_dir().join(format!("tl0-{name}-tests-{}", std::process::id()));
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let exe = dir.join("canaries");
    let r = root().join("src-tl");
    let list = std::fs::read_to_string(r.join("tests/canaries.files")).map_err(|e| e.to_string())?;
    let files: Vec<&str> = list.split_whitespace().collect();
    let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
        .arg("build0")
        .args(files.iter().map(|f| r.join(f)))
        .arg("-o")
        .arg(&exe)
        .output()
        .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err(format!("tlc build0 of the canary runner failed:\n{}", String::from_utf8_lossy(&out.stderr)));
    }
    Ok(exe)
}

/// Run a freshly written executable, retrying while the kernel still
/// considers it open for writing (ETXTBSY).
fn run(exe: &Path, arg: &Path) -> Output {
    let mut tries = 0;
    loop {
        match Command::new(exe).arg(arg).output() {
            Ok(o) => return o,
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 20 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => panic!("run {}: {e}", exe.display()),
        }
    }
}

/// The runner's exit code and stdout on examples/tip20_core.tl, computed
/// once per test process (name tells the test binaries' temp dirs apart).
pub fn report(name: &str) -> &'static (i32, String) {
    static OUT: OnceLock<(i32, String)> = OnceLock::new();
    OUT.get_or_init(|| {
        let exe = build(name).unwrap_or_else(|e| panic!("{e}"));
        let o = run(&exe, &root().join("examples/tip20_core.tl"));
        let text = String::from_utf8_lossy(&o.stdout).into_owned();
        eprint!("{text}");
        (o.status.code().unwrap_or(-1), text)
    })
}

/// Assert the runner passed and printed line.
pub fn expect_line(name: &str, line: &str) {
    let (code, text) = report(name);
    assert!(text.lines().any(|l| l == line), "the canary runner did not print '{line}':\n{text}");
    assert_eq!(*code, 0, "the canary runner failed:\n{text}");
}

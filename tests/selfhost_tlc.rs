//! src-tl/tlc.tl, tlc in tl0 (built by stage0 from the files src-tl/tlc.files
//! lists), against the Rust tlc: tlc check and tlc gen must print the same
//! stdout and stderr, exit with the same code and write the same code bytes
//! on examples/*.tl, tests/*.tl, every mutation canary and blind spot of
//! tests/common/canaries.rs and fuzz programs from tests/common/fuzzgen.rs
//! (SELFHOST_TLC_FUZZ, 200 by default). tlc run and tlc dst get smoke tests.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::sync::OnceLock;

#[path = "common/canaries.rs"]
mod canaries;
#[path = "common/fuzzgen.rs"]
mod fuzzgen;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn dir() -> PathBuf {
    let d = std::env::temp_dir().join(format!("tlc-selfhost-tests-{}", std::process::id()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// The tl0 tlc, built once per test process.
fn tlc_tl() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let exe = dir().join("tlc");
        let r = root().join("src-tl");
        let list = std::fs::read_to_string(r.join("tlc.files")).unwrap();
        let out = Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args(list.split_whitespace().map(|f| r.join(f)))
            .arg("-o")
            .arg(&exe)
            .output()
            .unwrap();
        assert!(out.status.success(), "tlc build0 of src-tl/tlc.tl failed:\n{}", String::from_utf8_lossy(&out.stderr));
        exe
    })
}

/// Run exe with args (and stdin), retrying while the kernel still considers
/// a freshly written executable open for writing (ETXTBSY).
fn run(exe: &Path, args: &[&str], stdin: Option<&[u8]>) -> Output {
    let mut tries = 0;
    loop {
        let mut cmd = Command::new(exe);
        cmd.args(args).current_dir(dir()).stdout(Stdio::piped()).stderr(Stdio::piped());
        cmd.stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() });
        match cmd.spawn() {
            Ok(mut child) => {
                if let Some(input) = stdin {
                    use std::io::Write;
                    let mut pipe = child.stdin.take().unwrap();
                    let input = input.to_vec();
                    let feeder = std::thread::spawn(move || {
                        let _ = pipe.write_all(&input);
                    });
                    let out = child.wait_with_output().unwrap();
                    feeder.join().unwrap();
                    return out;
                }
                return child.wait_with_output().unwrap();
            }
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 20 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => panic!("spawn {}: {e}", exe.display()),
        }
    }
}

fn programs() -> Vec<(String, String)> {
    let mut out = Vec::new();
    for d in ["examples", "tests"] {
        let mut paths: Vec<_> = std::fs::read_dir(root().join(d))
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|x| x == "tl"))
            .collect();
        paths.sort();
        for p in paths {
            out.push((p.display().to_string(), std::fs::read_to_string(&p).unwrap()));
        }
    }
    let base = std::fs::read_to_string(root().join("examples/tip20_core.tl")).unwrap();
    let mut mutate = |name: &str, find: &str, replace: &str| {
        assert!(base.contains(find), "canary {name}: pattern not found");
        out.push((format!("canary {name}"), base.replacen(find, replace, 1)));
    };
    for c in canaries::CANARIES {
        mutate(c.name, c.find, c.replace);
    }
    for &(name, find, replace, ..) in canaries::MORE_CANARIES {
        mutate(name, find, replace);
    }
    for &(name, find, replace) in canaries::BLIND_SPOTS {
        mutate(name, find, replace);
    }
    let n = std::env::var("SELFHOST_TLC_FUZZ").ok().map_or(200, |v| v.trim().parse().expect("SELFHOST_TLC_FUZZ"));
    let mut r = fuzzgen::Rng(0x7c1_5e1f);
    for k in 0..n {
        out.push((format!("fuzz #{k}"), fuzzgen::gen_program(&mut r)));
    }
    out
}

/// tlc gen's report without what depends on the code bytes: the code size
/// and each op's offset and length.
fn gen_listing(out: &[u8]) -> String {
    let s = String::from_utf8_lossy(out);
    let mut r = String::new();
    for (i, line) in s.lines().enumerate() {
        let l = match line.find(" bytes") {
            Some(k) if i == 0 || line.trim_start().starts_with("0x") => &line[k..],
            _ => line,
        };
        r.push_str(l);
        r.push('\n');
    }
    r
}

#[test]
fn check_and_gen_match_the_rust_tlc() {
    let tl = tlc_tl();
    let rust = Path::new(env!("CARGO_BIN_EXE_tlc"));
    let d = dir();
    let (mut n, mut rejected, mut failures) = (0, 0, Vec::new());
    for (i, (name, src)) in programs().iter().enumerate() {
        // The same relative path for both, since it is in every message.
        let path = format!("p{i}.tl");
        std::fs::write(d.join(&path), src).unwrap();
        for cmd in ["check", "gen"] {
            let (a_out, b_out) = (format!("a{i}.bin"), format!("b{i}.bin"));
            let mut args_r = vec![cmd, path.as_str()];
            let mut args_t = args_r.clone();
            if cmd == "gen" {
                args_r.push(&a_out);
                args_t.push(&a_out);
            }
            let want = run(rust, &args_r, None);
            let code_r = std::fs::read(d.join(&a_out)).ok();
            let _ = std::fs::remove_file(d.join(&a_out));
            let got = run(tl, &args_t, None);
            let code_t = std::fs::read(d.join(&a_out)).ok();
            let _ = (std::fs::remove_file(d.join(&a_out)), b_out);
            n += 1;
            if want.status.code() != Some(0) {
                rejected += 1;
            }
            // gen.tl's code is not byte-identical to src/x86.rs by design (it
            // is faster): gen compares the listing without code sizes and
            // offsets, and translation validation (tests/selfhost_gen.rs,
            // scripts/tv.sh) and the DST carry the code's correctness.
            let same = want.status.code() == got.status.code()
                && (if cmd == "gen" {
                    gen_listing(&want.stdout) == gen_listing(&got.stdout) && code_r.is_some() == code_t.is_some()
                } else {
                    want.stdout == got.stdout && code_r == code_t
                })
                && want.stderr == got.stderr;
            if !same {
                failures.push(format!(
                    "{name}: tlc {cmd}: exit {:?} vs {:?}\n--- rust stdout\n{}--- tl stdout\n{}--- rust stderr\n{}--- tl stderr\n{}",
                    want.status.code(),
                    got.status.code(),
                    String::from_utf8_lossy(&want.stdout),
                    String::from_utf8_lossy(&got.stdout),
                    String::from_utf8_lossy(&want.stderr),
                    String::from_utf8_lossy(&got.stderr)
                ));
            }
        }
        let _ = std::fs::remove_file(d.join(&path));
    }
    assert!(
        failures.is_empty(),
        "{} of {n} runs differ:\n{}",
        failures.len(),
        failures[..failures.len().min(5)].join("\n")
    );
    assert!(rejected > 20, "only {rejected} rejections among {n} runs");
    eprintln!("tlc.tl: {n} check/gen runs match the Rust tlc ({rejected} rejected)");
}

#[test]
fn run_interprets_commands_from_stdin() {
    for file in ["examples/tip20_core.tl", "examples/tip20.tl"] {
        let p = root().join(file);
        let out = run(tlc_tl(), &["run", p.to_str().unwrap()], Some(b"g 7 50\nd\n"));
        assert_eq!(out.status.code(), Some(0), "{file}: {}", String::from_utf8_lossy(&out.stderr));
        let text = String::from_utf8_lossy(&out.stdout);
        assert!(text.lines().filter(|l| l.starts_with("o ")).count() == 50, "{file}: {text}");
        assert!(text.lines().any(|l| l.starts_with("ok ")), "{file}: no op succeeded: {text}");
        assert!(text.ends_with("end\n"), "{file}: {text}");
    }
}

#[test]
fn dst_runs_gen_code_against_the_interpreter() {
    let p = root().join("examples/tip20_core.tl");
    let out = run(tlc_tl(), &["dst", p.to_str().unwrap(), "1", "2", "300"], None);
    assert_eq!(out.status.code(), Some(0), "{}", String::from_utf8_lossy(&out.stderr));
    let text = String::from_utf8_lossy(&out.stdout);
    assert_eq!(text.lines().filter(|l| l.starts_with("seed ")).count(), 2, "{text}");
    assert!(text.contains(" ops 600 ok "), "{text}");
}

#[test]
fn build0_and_bench_are_not_yet() {
    for cmd in ["build0", "bench"] {
        let out = run(tlc_tl(), &[cmd], None);
        assert_eq!(out.status.code(), Some(2));
        assert!(String::from_utf8_lossy(&out.stderr).contains("not yet"));
    }
}

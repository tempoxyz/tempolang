//! Differential test of the tl0 interpreter (src-tl/interp.tl) against
//! tempolang::interp. The tl0 driver generates the random operations itself
//! ("g SEED N", see src-tl/drivers/interp.tl) and echoes each op line before
//! its outcome line; this test replays every echoed op through the Rust
//! interpreter and compares the outcome line (outcome, cell count, state
//! hash, failing invariant) and the final sorted state dump.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

mod common;

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;

use common::env_u64;
use tempolang::ast::Program;
use tempolang::interp::{Interp, Key, Outcome, check_invariants};
use tempolang::num::U256;
use tempolang::parse::parse;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn exe() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let exe = std::env::temp_dir().join(format!("tl0-interp-tests-{}", std::process::id()));
        let r = root().join("src-tl");
        let files = [
            "rt.tl",
            "u256.tl",
            "num.tl",
            "lex.tl",
            "parse.tl",
            "interp.tl",
            "drivers/interp.tl",
            "drivers/interp_main.tl",
        ];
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

fn spawn(exe: &Path) -> std::process::Child {
    for _ in 0..100 {
        match Command::new(exe).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                std::thread::sleep(std::time::Duration::from_millis(10))
            }
            other => return other.unwrap(),
        }
    }
    panic!("executable stayed busy");
}

/// (exit code, stdout, stderr)
fn run(stdin: Vec<u8>) -> (i32, String, String) {
    let mut child = spawn(exe());
    let mut pipe = child.stdin.take().unwrap();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&stdin);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (
        out.status.code().unwrap_or(-1),
        String::from_utf8_lossy(&out.stdout).into_owned(),
        String::from_utf8_lossy(&out.stderr).into_owned(),
    )
}

fn limbs(v: U256) -> String {
    format!("{} {} {} {}", v.0[0], v.0[1], v.0[2], v.0[3])
}

fn cell_hash(k: &Key, v: U256) -> u64 {
    let mut h = 0xcbf29ce484222325u64;
    for w in [k.state as u64].into_iter().chain(k.k0.0).chain(k.k1.0).chain(v.0) {
        h = (h ^ w).wrapping_mul(0x100000001b3);
    }
    h
}

fn tail(s: &str) -> &str {
    let n = s.len().saturating_sub(600);
    &s[s.ceil_char_boundary(n)..]
}

#[derive(Default)]
struct Stats {
    ops: u64,
    ok: u64,
    reverts: u64,
    alias_ok: u64,
    puts: u64,
}

/// Replay op lines through the Rust interpreter, checking each outcome line
/// from got (and, with echo, the op line before it), then the final dump.
fn replay(name: &str, prog: &Program, input: &[u8], echo: Option<&[&str]>, stats: &mut Stats) {
    let (code, out, err) = run(input.to_vec());
    assert!(code == 0, "{name}: exit {code}\nstderr: {}\nstdout tail: {}", tail(&err), tail(&out));
    let mut lines = out.lines();
    let mut interp = Interp::new(prog);
    let mut n = 0usize;
    let mut pending = echo.map(|e| e.iter());
    loop {
        let first = lines.next().unwrap_or_else(|| panic!("{name}: eof after {n} ops"));
        if echo.is_none()
            && let Some(rest) = first.strip_prefix("x ")
        {
            // The generator's environment write: x S k0 k1 v.
            let w: Vec<u64> = rest.split_whitespace().map(|t| t.parse().unwrap()).collect();
            assert_eq!(w.len(), 13, "{name}: {first:?}");
            let u = |i: usize| U256([w[i], w[i + 1], w[i + 2], w[i + 3]]);
            interp.state.put(Key { state: w[0] as u8, k0: u(1), k1: u(5) }, u(9));
            stats.puts += 1;
            continue;
        }
        let op_line = match &mut pending {
            Some(it) => match it.next() {
                Some(l) => l.to_string(),
                None => String::new(),
            },
            None => first.to_string(),
        };
        if !op_line.starts_with("o ") {
            // Start of the dump: first is its first line.
            let mut got: Vec<String> = Vec::new();
            let mut l = first;
            while l != "end" {
                got.push(l.to_string());
                l = lines.next().unwrap_or_else(|| panic!("{name}: eof in dump"));
            }
            got.sort();
            let mut want: Vec<String> = interp
                .state
                .cells
                .iter()
                .map(|(k, v)| format!("cell {} {} {} {}", k.state, limbs(k.k0), limbs(k.k1), limbs(*v)))
                .collect();
            want.sort();
            assert!(
                got == want,
                "{name}: dump after {n} ops differs: want {} cells, got {}\n first want-only: {:?}\n first got-only: {:?}",
                want.len(),
                got.len(),
                want.iter().find(|l| !got.contains(l)),
                got.iter().find(|l| !want.contains(l)),
            );
            return;
        }
        let outcome_line =
            if echo.is_some() { first } else { lines.next().unwrap_or_else(|| panic!("{name}: eof after op line")) };
        let nums: Vec<u64> = op_line[2..].split_whitespace().map(|t| t.parse().unwrap()).collect();
        let k = nums[0] as usize;
        let args: Vec<U256> = nums[1..].chunks(4).map(|c| U256([c[0], c[1], c[2], c[3]])).collect();
        assert_eq!(args.len(), prog.ops[k].params.len(), "{name}: op {n}: arity in {op_line:?}");
        let out = interp.call(k, &args);
        let (kind, ename) = match out {
            Outcome::Ok => ("ok", "-"),
            Outcome::Revert(e) => ("revert", e),
            Outcome::Fault(f) => ("fault", f),
        };
        let hash = interp.state.cells.iter().fold(0u64, |a, (k, v)| a.wrapping_add(cell_hash(k, *v)));
        let inv = check_invariants(prog, &interp.state).unwrap_or("-");
        let want = format!("{kind} {ename} {} {hash} {inv}", interp.state.cells.len());
        assert!(outcome_line == want, "{name}: op#{n} {op_line}\n want: {want}\n  got: {outcome_line}");
        stats.ops += 1;
        let params = &prog.ops[k].params;
        match out {
            Outcome::Ok => {
                stats.ok += 1;
                let addr = |i: usize| params[i].ty == tempolang::ast::Ty::Address;
                if (0..args.len()).any(|x| (x + 1..args.len()).any(|y| addr(x) && addr(y) && args[x] == args[y])) {
                    stats.alias_ok += 1;
                }
            }
            Outcome::Revert(_) => stats.reverts += 1,
            Outcome::Fault(_) => {}
        }
        n += 1;
    }
}

fn program(name: &str) -> (String, Program) {
    let src = std::fs::read_to_string(root().join(name)).unwrap();
    let prog = parse(&src).unwrap_or_else(|d| panic!("{name} parses: {}", d.kind.name()));
    (src, prog)
}

fn with_ops(src: &str, ops: &str) -> Vec<u8> {
    let mut input = src.as_bytes().to_vec();
    input.push(0);
    input.extend_from_slice(ops.as_bytes());
    input
}

#[test]
fn tl0_interp_matches_the_rust_interp() {
    let n_seeds = env_u64("TL_SEEDS").unwrap_or(8);
    let n_ops = env_u64("TL_OPS").unwrap_or(10_000);
    let mut total = Stats::default();
    for name in ["examples/tip20_core.tl", "examples/tip20.tl", "examples/fees.tl", "tests/cover.tl"] {
        let (src, prog) = program(name);
        let mut stats = Stats::default();
        for s in 0..n_seeds {
            let seed = 0x5e1f0001 + s;
            let label = format!("{name} seed {seed:#x}");
            replay(&label, &prog, &with_ops(&src, &format!("g {seed} {n_ops}\nd\n")), None, &mut stats);
        }
        eprintln!(
            "tl0 interp: {name}: {} ops, {} ok, {} reverted, {} aliased ok, {} environment writes",
            stats.ops, stats.ok, stats.reverts, stats.alias_ok, stats.puts
        );
        assert_eq!(stats.ops, n_seeds * n_ops, "{name}: every generated op was replayed");
        assert!(stats.ok > 0 && stats.reverts > 0, "{name}: vacuous run");
        total.ops += stats.ops;
        total.alias_ok += stats.alias_ok;
    }
    assert!(total.alias_ok > 0, "no aliased ok op");
    eprintln!("tl0 interp: {} ops matched", total.ops);
}

#[test]
fn tl0_interp_runs_a_hand_written_stream() {
    let (src, prog) = program("examples/tip20_core.tl");
    // Every op once with all-zero args, then once with max-ish args.
    let mut ops = String::new();
    let mut echo = Vec::new();
    for pass in 0..2 {
        for (k, op) in prog.ops.iter().enumerate() {
            let mut line = format!("o {k}");
            for p in &op.params {
                let v = match p.ty {
                    _ if pass == 0 => U256::ZERO,
                    tempolang::ast::Ty::Address => U256::ONE,
                    tempolang::ast::Ty::U64 => U256::from_u64(u64::MAX),
                    _ => U256::MAX,
                };
                line.push(' ');
                line.push_str(&limbs(v));
            }
            ops.push_str(&line);
            ops.push('\n');
            echo.push(line);
        }
    }
    ops.push_str("d\n");
    let echo: Vec<&str> = echo.iter().map(|s| s.as_str()).collect();
    let mut stats = Stats::default();
    replay("hand-written stream", &prog, &with_ops(&src, &ops), Some(&echo), &mut stats);
    assert_eq!(stats.ops as usize, 2 * prog.ops.len());
}

#[test]
fn tl0_interp_reports_parse_errors_like_the_rust_parser() {
    let broken =
        ["ledger x; state s: u256 op", "ledger x; state a: map[address] u256; op f() { a[1] += 1; }", "state s: u256;"];
    for src in broken {
        let want = match parse(src) {
            Ok(_) => panic!("{src:?} should not parse"),
            Err(d) => format!("error {} {}\n", d.kind.name(), d.line),
        };
        let (code, out, err) = run(with_ops(src, ""));
        assert_eq!((code, out.as_str()), (1, want.as_str()), "{src:?}: stderr {}", tail(&err));
    }
}

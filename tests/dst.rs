//! Deterministic simulation: a seeded PRNG drives long random operation
//! sequences through the interpreter (the executable spec) and the x86-64
//! code compiled from the same source, side by side. After every operation
//! the outcomes (ok, or the same revert) and every state cell must match,
//! and every invariant must hold on both. The seed alone replays a run:
//!
//!   TL_SEED=0x5eed0007 cargo test --release --test dst       one seed
//!   TL_SEEDS=256 TL_OPS=50000 cargo test --release --test dst  more seeds, longer runs
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

mod common;

use std::io::Write;

use common::{Pair, Rng, Trace, env_u64};
use tempolang::ast::{Program, StmtKind, Ty};
use tempolang::exec::PoolCells;
use tempolang::interp::{Interp, Key, Outcome};
use tempolang::num::U256;
use tempolang::parse::parse;

const BASE: &str = include_str!("../examples/tip20_core.tl");

/// A small address pool so from == to and other aliasing happen often. It
/// includes 0, a TIP-20-prefixed address and the largest address.
fn pool() -> Vec<U256> {
    vec![
        U256::ZERO,
        U256::from_u64(1),
        U256::from_u64(2),
        U256::from_u64(3),
        U256::parse("0x20c0000000000000000000000000000000000001").unwrap(),
        U256::MAX_ADDRESS,
    ]
}

#[derive(Default, Clone, Copy)]
struct Stats {
    ops: u64,
    ok: u64,
    reverts: u64,
    /// Successful operations where two address arguments were equal.
    alias_ok: u64,
    /// Successful transfer_from calls against an infinite allowance.
    infinite_allowance_ok: u64,
    zero_amount_ok: u64,
    per_op_ok: [u64; 16],
    per_op_revert: [u64; 16],
}

impl Stats {
    fn add(&mut self, b: &Stats) {
        self.ops += b.ops;
        self.ok += b.ok;
        self.reverts += b.reverts;
        self.alias_ok += b.alias_ok;
        self.infinite_allowance_ok += b.infinite_allowance_ok;
        self.zero_amount_ok += b.zero_amount_ok;
        for i in 0..16 {
            self.per_op_ok[i] += b.per_op_ok[i];
            self.per_op_revert[i] += b.per_op_revert[i];
        }
    }
}

struct Run {
    stats: Stats,
    store: PoolCells,
    /// Hash of every outcome, for the replay check.
    trace: u64,
}

fn interesting(r: &mut Rng, interp: &Interp, pool: &[U256], n_vars: usize) -> U256 {
    let existing = {
        let v = r.below(n_vars) as u8;
        let k0 = pool[r.below(pool.len())];
        let k1 = pool[r.below(pool.len())];
        interp.state.get(&Key { state: v, k0, k1 })
    };
    match r.below(16) {
        0 | 1 => U256::ZERO,
        2 => U256::ONE,
        3 => U256::from_u64(r.next() & 0xffff),
        4 => U256::MAX,
        5 => U256::MAX_U128,
        6 => U256::MAX_U128.wrapping_add(U256::ONE),
        7 => U256::MAX.wrapping_sub(U256::ONE),
        8..=10 => existing,
        11 => existing.wrapping_add(U256::ONE),
        12 => existing.wrapping_sub(U256::ONE),
        13 => r.u256(),
        14 => r.u128(),
        _ => U256::from_u64(r.next()),
    }
}

fn address(r: &mut Rng, pool: &[U256]) -> U256 {
    // Favour the first three addresses so aliasing is common.
    if r.boolean() { pool[r.below(3)] } else { pool[r.below(pool.len())] }
}

fn fail(seed: u64, i: u64, msg: String) -> String {
    format!("DST FAILURE seed={seed:#x} op#{i}: {msg}\nreplay: TL_SEED={seed:#x} cargo test --release --test dst")
}

fn run_seed(prog: &Program, seed: u64, n_ops: u64) -> Result<Run, String> {
    let pool = pool();
    let mut r = Rng(seed);
    let mut pair = Pair::new(prog, &pool);
    let mut stats = Stats::default();
    let mut trace = Trace::new(seed);
    let transfer_from = prog.op("transfer_from");
    let allowance = prog.state("allowance").expect("allowance state") as u8;
    let n_vars = prog.states.len();

    for i in 0..n_ops {
        let op_index = r.below(prog.ops.len());
        let op = &prog.ops[op_index];
        let mut args = Vec::with_capacity(op.params.len());
        for p in &op.params {
            let a = if p.ty == Ty::Address {
                address(&mut r, &pool)
            } else {
                interesting(&mut r, &pair.interp, &pool, n_vars)
            };
            args.push(a);
        }
        let pre_allowance = if transfer_from == Some(op_index) {
            pair.interp.state.get(&Key { state: allowance, k0: args[1], k1: args[0] })
        } else {
            U256::ZERO
        };

        let want = pair.step(op_index, &args).map_err(|m| fail(seed, i, m))?;

        // Coverage and trace.
        stats.ops += 1;
        trace.update(&(op_index as u64).to_le_bytes());
        match want {
            Outcome::Ok => {
                stats.ok += 1;
                stats.per_op_ok[op_index] += 1;
                trace.update(b"ok");
                let mut alias = false;
                for x in 0..op.params.len() {
                    for y in x + 1..op.params.len() {
                        if op.params[x].ty == Ty::Address && op.params[y].ty == Ty::Address && args[x] == args[y] {
                            alias = true;
                        }
                    }
                }
                if alias {
                    stats.alias_ok += 1;
                }
                if op.params.last().is_some_and(|p| p.ty == Ty::U256) && args.last() == Some(&U256::ZERO) {
                    stats.zero_amount_ok += 1;
                }
                if transfer_from == Some(op_index) && pre_allowance == U256::MAX {
                    stats.infinite_allowance_ok += 1;
                }
            }
            Outcome::Revert(name) => {
                stats.reverts += 1;
                stats.per_op_revert[op_index] += 1;
                trace.update(name.as_bytes());
            }
            Outcome::Fault(_) => unreachable!("step reports faults as failures"),
        }
    }
    Ok(Run { stats, store: pair.store, trace: trace.0 })
}

fn base() -> Program {
    parse(BASE).expect("tip20_core.tl parses")
}

#[test]
fn dst_interpreter_and_native_code_agree() {
    let prog = base();
    let one = env_u64("TL_SEED");
    let first = one.unwrap_or(0x5eed0001);
    let n_seeds = if one.is_some() { 1 } else { env_u64("TL_SEEDS").unwrap_or(32) };
    let n_ops = env_u64("TL_OPS").unwrap_or(40_000);
    eprintln!("dst: {n_seeds} seed(s) from {first:#x}, {n_ops} ops each");
    let mut total = Stats::default();
    for s in 0..n_seeds {
        let seed = first + s;
        // Straight to stderr, past the test harness's capture, so even a
        // crash in native code (a ud2 trap) names its seed.
        let _ = writeln!(std::io::stderr(), "dst: seed={seed:#x}");
        match run_seed(&prog, seed, n_ops) {
            Ok(run) => total.add(&run.stats),
            Err(msg) => panic!("{msg}"),
        }
    }
    eprintln!(
        "dst: {} ops: {} ok, {} reverted; ok with aliased addresses {}, with zero amount {}, transfer_from on infinite allowance {}",
        total.ops, total.ok, total.reverts, total.alias_ok, total.zero_amount_ok, total.infinite_allowance_ok
    );
    for (i, op) in prog.ops.iter().enumerate() {
        eprintln!("dst:   {}: {} ok, {} reverted", op.name, total.per_op_ok[i], total.per_op_revert[i]);
    }

    // The run must not be vacuous: every operation succeeded and reverted
    // somewhere, aliasing and the infinite allowance were exercised.
    if one.is_none() && n_seeds * n_ops >= 10_000 {
        for (i, op) in prog.ops.iter().enumerate() {
            assert!(total.per_op_ok[i] > 0, "{} never succeeded", op.name);
            if matches!(op.body.first().map(|s| &s.kind), Some(StmtKind::Require { .. })) {
                assert!(total.per_op_revert[i] > 0, "{} never reverted", op.name);
            }
        }
        assert!(total.alias_ok > 0);
        assert!(total.zero_amount_ok > 0);
        assert!(total.infinite_allowance_ok > 0);
    }
}

#[test]
fn dst_a_seed_replays_exactly() {
    let prog = base();
    let a = run_seed(&prog, 0xdecaf, 5_000).unwrap();
    let b = run_seed(&prog, 0xdecaf, 5_000).unwrap();
    assert_eq!(a.trace, b.trace);
    assert_eq!(a.store, b.store);
    let c = run_seed(&prog, 0xdecaf + 1, 5_000).unwrap();
    assert_ne!(a.trace, c.trace);
}

/// The DST in tl0 (src-tl/dst/*.tl over the tl0 runtime, lexer, parser and
/// interpreter), built once per test process with tlc build0.
fn tl0_dst() -> &'static std::path::Path {
    static EXE: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();
    EXE.get_or_init(|| {
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
        let dir = std::env::temp_dir().join(format!("tl-dst-tl0-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let exe = dir.join("dst");
        let files = ["rt", "u256", "num", "lex", "parse", "interp"].map(|f| root.join(format!("src-tl/{f}.tl")));
        let dst = ["rng", "store", "native", "main", "stdin"].map(|f| root.join(format!("src-tl/dst/{f}.tl")));
        let out = std::process::Command::new(env!("CARGO_BIN_EXE_tlc"))
            .arg("build0")
            .args(&files)
            .args(&dst)
            .arg("-o")
            .arg(&exe)
            .output()
            .unwrap();
        assert!(out.status.success(), "tlc build0 dst: {}", String::from_utf8_lossy(&out.stderr));
        exe
    })
}

/// The tl0 DST's stdin: the program, tlc gen's listing and its machine code.
fn tl0_dst_input(listing_edit: impl Fn(String) -> String) -> Vec<u8> {
    let dir = tl0_dst().parent().unwrap().to_path_buf();
    let src = dir.join("tip20_core.tl");
    std::fs::write(&src, BASE).unwrap();
    let code = dir.join(format!("code-{:?}.bin", std::thread::current().id()));
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_tlc")).arg("gen").arg(&src).arg(&code).output().unwrap();
    assert!(out.status.success(), "tlc gen: {}", String::from_utf8_lossy(&out.stderr));
    let mut input = BASE.as_bytes().to_vec();
    input.push(0);
    input.extend(listing_edit(String::from_utf8(out.stdout).unwrap()).as_bytes());
    input.push(0);
    input.extend(std::fs::read(&code).unwrap());
    input
}

/// Run the tl0 DST: (exit code, stdout).
fn run_tl0_dst(input: &[u8], args: &[String]) -> (Option<i32>, String) {
    use std::process::{Command, Stdio};
    let mut tries = 0;
    let mut child = loop {
        match Command::new(tl0_dst()).args(args).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 100 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            r => break r.unwrap(),
        }
    };
    let mut pipe = child.stdin.take().unwrap();
    let data = input.to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&data);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code(), String::from_utf8(out.stdout).unwrap())
}

/// The tl0 DST (tl0 interpreter against native code, every cell and
/// invariant after each op) draws the same operations as run_seed and sees
/// the same outcomes: its FNV-1a trace for each seed equals the Rust DST's.
#[test]
fn tl0_dst_matches_the_rust_dst() {
    let prog = base();
    let first = env_u64("TL_SEED").unwrap_or(0x5eed0001);
    let n_seeds = env_u64("TL_TL0_SEEDS").unwrap_or(8);
    let n_ops = env_u64("TL_TL0_OPS").unwrap_or(20_000);
    let input = tl0_dst_input(|l| l);
    let args = [format!("{first:#x}"), n_seeds.to_string(), n_ops.to_string()];
    let (code, out) = run_tl0_dst(&input, &args);
    assert_eq!(code, Some(0), "tl0 dst: {out}");
    let mut matched = 0;
    for s in 0..n_seeds {
        let seed = first + s;
        let want = run_seed(&prog, seed, n_ops).unwrap();
        let line = format!(
            "seed {seed:#x} ops {n_ops} ok {} reverts {} trace {:#x}",
            want.stats.ok, want.stats.reverts, want.trace
        );
        assert!(out.lines().any(|l| l == line), "seed {seed:#x}: want '{line}' in\n{out}");
        matched += n_ops;
    }
    eprintln!("dst: tl0 DST matched the Rust DST on {matched} ops ({n_seeds} seeds)");
}

/// A wrong native mapping (mint's balance cell aliased to total_supply)
/// makes the native state differ from the tl0 interpreter's, and the tl0 DST
/// names the seed and the op.
#[test]
fn tl0_dst_reports_a_failure_with_its_seed() {
    let input = tl0_dst_input(|l| {
        let bad = l.replace("[supply_cap, total_supply, balance[to]]", "[supply_cap, total_supply, total_supply]");
        assert_ne!(bad, l);
        bad
    });
    let (code, out) = run_tl0_dst(&input, &["0x5eed0001".into(), "1".into(), "1000".into()]);
    assert_eq!(code, Some(1), "{out}");
    assert!(out.starts_with("DST FAILURE seed=0x5eed0001 op#") && out.contains("cells differ after op mint"), "{out}");
}

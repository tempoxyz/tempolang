//! tl-oracle: run random TIP-20 operation sequences through tl and Tempo's
//! Rust TIP-20 precompile, and report every divergence.
//!
//!   cargo run --release -j2                      # both programs, 16 seeds x 4000 ops x {T7, T15}
//!   ORACLE_PROGRAM=full cargo run --release      # tip20.tl only (interp, native, reference)
//!   ORACLE_PROGRAM=core cargo run --release      # tip20_core.tl only (interp, reference)
//!   ORACLE_SEEDS=64 ORACLE_OPS=20000 cargo run --release
//!   ORACLE_SEED=0x5eed0003 cargo run --release   # replay one seed
//!   ORACLE_SOAK=200 cargo run --release          # 200 fresh seeds of tip20.tl; prints each failing seed
//!   cargo run --release -- record t.trc T15      # a PROTOCOL.md trace of one seed
//!   cargo run --release -- replay t.trc          # replay a trace through tl's interpreter
//!
//! Exit status 1 when any divergence outside the known classes was found.

use tempo_chainspec::hardfork::TempoHardfork;
use tl_oracle::*;

fn env_u64(name: &str, default: u64) -> u64 {
    match std::env::var(name) {
        Ok(v) => {
            let v = v.trim();
            match v.strip_prefix("0x") {
                Some(h) => u64::from_str_radix(h, 16).expect("hex number"),
                None => v.parse().expect("number"),
            }
        }
        Err(_) => default,
    }
}

// T7: _transfer's pre-T8 path and the token-stored policy id (pre-T9); T15:
// the latest fork (sdec on the balance slot, the registry-stored policy id,
// zone portals protected).
const FORKS: [TempoHardfork; 2] = [TempoHardfork::T7, TempoHardfork::T15];

fn seeds(base: u64, n: u64) -> Vec<u64> {
    match std::env::var("ORACLE_SEED") {
        Ok(_) => vec![env_u64("ORACLE_SEED", 0)],
        Err(_) => (0..n).map(|i| base + i).collect(),
    }
}

fn run_core(ops: usize, actors: usize) -> bool {
    let prog = load_program();
    let probe = env_u64("ORACLE_PROBE", 0) != 0;
    let pool = if probe { probe_pool(actors) } else { pool(actors) };
    let mut report = Report::default();
    let t0 = std::time::Instant::now();
    for fork in FORKS {
        for seed in seeds(0x5eed_0000, env_u64("ORACLE_SEEDS", 16)) {
            run_seed_with(&prog, fork, seed, ops, &pool, &mut report);
        }
    }
    let count = |k: Kind| report.divergences.iter().filter(|d| d.kind == k).count();
    println!(
        "core (tip20_core.tl): {} ops ({} ok, {} reverted) on {:?}, {} matched, divergences: {} outcome, {} reason, {} state, {} invariant ({:.1}s)",
        report.ops,
        report.ok,
        report.reverted,
        FORKS.map(fork_name),
        report.matched,
        count(Kind::Outcome),
        count(Kind::Reason),
        count(Kind::State),
        count(Kind::Invariant),
        t0.elapsed().as_secs_f64()
    );
    let mut unknown = false;
    for (class, count, d) in classes(&report.divergences) {
        let known = class == KNOWN_MINT_OVERFLOW;
        unknown |= !known;
        println!("  {count} x {class}{}", if known { " [known]" } else { "" });
        println!("    first: seed={:#x} fork={:?} step={} op={:?}", d.seed, d.fork, d.step, d.op);
        println!("    tl:  {}\n    ref: {}", d.tl, d.reference);
    }
    !unknown
}

fn print_full(report: &full::Report, secs: f64) {
    let count = |p: full::Pair| report.divergences.iter().filter(|d| d.pair == p).count();
    println!(
        "full (tip20.tl): {} ops + {} registry steps ({} ok, {} reverted) on {:?}, {} matched on interp, native and reference, divergences: {} interp/reference, {} native/interp ({:.1}s)",
        report.ops,
        report.env_steps,
        report.ok,
        report.reverted,
        FORKS.map(fork_name),
        report.matched,
        count(full::Pair::InterpRef),
        count(full::Pair::NativeInterp),
        secs
    );
    for (class, count, d) in full::classes(&report.divergences) {
        let known = full::known(&d).map(|k| format!(" [known: {k}]")).unwrap_or_default();
        println!("  {count} x {class}{known}");
        println!("    first: seed={:#x} fork={:?} step={} {}", d.seed, d.fork, d.step, d.op);
        println!("    {} | {}", d.left, d.right);
    }
}

fn run_full(ops: usize, actors: usize) -> bool {
    let prog = full::load_full();
    let mut report = full::Report::new(&prog);
    let t0 = std::time::Instant::now();
    for fork in FORKS {
        for seed in seeds(0x5eed_0000, env_u64("ORACLE_SEEDS", 16)) {
            full::run_seed(&prog, fork, seed, ops, actors, &mut report);
        }
    }
    print_full(&report, t0.elapsed().as_secs_f64());
    if env_u64("ORACLE_VERBOSE", 0) != 0 {
        for (i, op) in prog.ops.iter().enumerate() {
            println!("  {}: {} ok, {} reverted", op.name, report.per_op_ok[i], report.per_op_revert[i]);
        }
        println!("  reference reverts seen: {:?}", report.reasons);
    }
    report.divergences.iter().all(|d| full::known(d).is_some())
}

/// Many fresh seeds of tip20.tl on both forks; each failing seed is printed
/// with the command that replays it.
fn soak(n: u64, ops: usize, actors: usize) -> bool {
    let prog = full::load_full();
    let base = match std::env::var("ORACLE_BASE") {
        Ok(_) => env_u64("ORACLE_BASE", 0),
        Err(_) => {
            let nanos =
                std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
            (nanos as u64).wrapping_mul(0x9e37_79b9_7f4a_7c15) >> 16
        }
    };
    println!("soak: {n} seeds from {base:#x}, {ops} ops each, forks {:?}", FORKS.map(fork_name));
    let mut total = full::Report::new(&prog);
    let mut failed = 0u64;
    let t0 = std::time::Instant::now();
    for seed in (0..n).map(|i| base.wrapping_add(i)) {
        for fork in FORKS {
            let mut r = full::Report::new(&prog);
            full::run_seed(&prog, fork, seed, ops, actors, &mut r);
            if let Some(d) = r.divergences.iter().find(|d| full::known(d).is_none()) {
                failed += 1;
                println!(
                    "FAIL seed={seed:#x} fork={fork:?}: {} divergences, first unknown at step {}: {}\n  {} | {}\n  replay: ORACLE_PROGRAM=full ORACLE_SEED={seed:#x} ORACLE_OPS={ops} cargo run --release",
                    r.divergences.len(),
                    d.step,
                    d.class(),
                    d.left,
                    d.right
                );
            }
            total.ops += r.ops;
            total.matched += r.matched;
            total.env_steps += r.env_steps;
            total.ok += r.ok;
            total.reverted += r.reverted;
            total.divergences.extend(r.divergences);
        }
    }
    print_full(&total, t0.elapsed().as_secs_f64());
    println!("soak: {failed} failing (seed, fork) runs of {}", n * FORKS.len() as u64);
    failed == 0
}

/// tl-oracle record <path> [T7|T15]: one seed (ORACLE_SEED, ORACLE_OPS steps)
/// recorded as a PROTOCOL.md trace. tl-oracle replay <path>: replay a trace
/// through tl's interpreter.
fn subcommand(args: &[String]) -> Option<bool> {
    let prog = full::load_full();
    match args.first().map(String::as_str) {
        Some("record") => {
            let path = args.get(1).expect("record <path> [T7|T15]");
            let fork =
                if args.get(2).map(String::as_str) == Some("T7") { TempoHardfork::T7 } else { TempoHardfork::T15 };
            let seed = env_u64("ORACLE_SEED", 0x5eed_0000);
            let steps = env_u64("ORACLE_OPS", 2000) as usize;
            let mut out = std::io::BufWriter::new(std::fs::File::create(path).expect("create trace"));
            let ops = proto::record(&prog, fork, seed, steps, env_u64("ORACLE_ACTORS", 4) as usize, &mut out)
                .expect("write trace");
            println!("record: {path}: seed={seed:#x} fork={fork:?} {steps} steps, {ops} ops");
            Some(true)
        }
        Some("replay") => {
            let path = args.get(1).expect("replay <path>");
            let mut f = std::io::BufReader::new(std::fs::File::open(path).expect("open trace"));
            let r = proto::replay(&prog, &mut f).expect("replay");
            println!("replay: {} ops, {} matched, {} divergences", r.ops, r.matched, r.divergences.len());
            for d in r.divergences.iter().take(10) {
                println!("  op#{} {}: {}", d.0, d.1, d.2);
            }
            Some(r.divergences.is_empty())
        }
        _ => None,
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let Some(ok) = subcommand(&args) {
        std::process::exit(if ok { 0 } else { 1 });
    }
    let ops = env_u64("ORACLE_OPS", 4000) as usize;
    let actors = env_u64("ORACLE_ACTORS", 4) as usize;
    let soak_n = env_u64("ORACLE_SOAK", 0);
    let ok = if soak_n > 0 {
        soak(soak_n, ops, actors)
    } else {
        let program = std::env::var("ORACLE_PROGRAM").unwrap_or_else(|_| "both".into());
        let core = matches!(program.as_str(), "core" | "both") && run_core(ops, actors);
        let core_ok = !matches!(program.as_str(), "core" | "both") || core;
        let full_ok = !matches!(program.as_str(), "full" | "both") || run_full(ops, actors);
        core_ok && full_ok
    };
    if !ok {
        std::process::exit(1);
    }
}

//! The tl0 replay driver of the differential oracle (src-tl/oracle/replay.tl,
//! src-tl/drivers/oracle_replay.tl) against tlc's Rust interpreter. The test
//! writes traces in the tl-ref wire protocol (oracle/PROTOCOL.md, v1) from
//! tempolang::interp: NEW, genesis CELLS, then per step EXTERNS (random
//! extern cells), OP (the Rust outcome) and CELLS (the Rust state), with an
//! ENV step every 50 steps whose CELLS the driver must load silently. The
//! driver must replay a faithful trace with 0 divergences and report a
//! mutated one (one cell value, one outcome) as exactly 2. Traces recorded
//! from Tempo's reference (~/pyramid-workspace/oracle-traces/*.trc, or
//! TL_ORACLE_TRACES) are replayed when present.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::OnceLock;

use tempolang::ast::{Program, StateKind, Ty};
use tempolang::interp::{Interp, Key, Outcome};
use tempolang::num::U256;
use tempolang::parse::parse;

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn exe() -> &'static Path {
    static EXE: OnceLock<PathBuf> = OnceLock::new();
    EXE.get_or_init(|| {
        let exe = std::env::temp_dir().join(format!("tl0-oracle-replay-{}", std::process::id()));
        let r = root().join("src-tl");
        let files = [
            "rt.tl",
            "u256.tl",
            "lex.tl",
            "parse.tl",
            "num.tl",
            "prover.tl",
            "check.tl",
            "interp.tl",
            "sys.tl",
            "oracle/replay.tl",
            "drivers/oracle_replay.tl",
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

/// (exit code, stdout) of the driver on a program and a trace.
fn replay(prog: &Path, trace: &Path) -> (i32, String) {
    run(prog.as_os_str(), trace)
}

fn run(a: &std::ffi::OsStr, trace: &Path) -> (i32, String) {
    for _ in 0..100 {
        match Command::new(exe()).arg(a).arg(trace).output() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                std::thread::sleep(std::time::Duration::from_millis(10))
            }
            Err(e) => panic!("spawn: {e}"),
            Ok(out) => {
                return (out.status.code().unwrap_or(-1), String::from_utf8_lossy(&out.stdout).into_owned());
            }
        }
    }
    panic!("executable stayed busy");
}

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e3779b97f4a7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^ (z >> 31)
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
}

/// A name packed into one word: byte i of the name is byte i of the word.
fn name(s: &str) -> U256 {
    assert!(s.len() <= 32, "name too long: {s}");
    let mut l = [0u64; 4];
    for (i, b) in s.bytes().enumerate() {
        l[i / 8] |= (b as u64) << (8 * (i % 8));
    }
    U256(l)
}

fn small(v: u64) -> U256 {
    U256([v, 0, 0, 0])
}

const MAX: U256 = U256([u64::MAX; 4]);
const MAX_U128: U256 = U256([u64::MAX, u64::MAX, 0, 0]);

#[derive(Default)]
struct Trace(Vec<u8>);

impl Trace {
    fn frame(&mut self, tag: u32, words: &[U256]) {
        self.0.extend_from_slice(&tag.to_le_bytes());
        self.0.extend_from_slice(&(words.len() as u32).to_le_bytes());
        for w in words {
            for l in w.0 {
                self.0.extend_from_slice(&l.to_le_bytes());
            }
        }
    }
}

/// Mutations for the negative test, by step number (0-based, ENV steps
/// counted): the op's outcome flipped, and one compared cell's value
/// changed (in the trace and in the generator's state, so the divergence
/// is reported once).
#[derive(Clone, Copy, Default)]
struct Mutate {
    flip: Option<usize>,
    cell: Option<usize>,
}

struct Gen<'p> {
    prog: &'p Program,
    universe: Vec<U256>,
    cells: Vec<Key>,
    externs: Vec<Key>,
}

impl<'p> Gen<'p> {
    fn new(prog: &'p Program) -> Self {
        let mut universe: Vec<U256> = (0..4u64).map(|i| U256([0x1000 + i, 0, 0xa0 + i, 0])).collect();
        universe.push(U256::ZERO);
        universe.push(U256([1, 0, 0x20c0_0000, 0]));
        let mut g = Gen { prog, universe, cells: Vec::new(), externs: Vec::new() };
        for (i, s) in prog.states.iter().enumerate() {
            let keys = match s.kind {
                StateKind::Scalar => vec![(U256::ZERO, U256::ZERO)],
                StateKind::Map1 => g.domain(s.keys[0]).into_iter().map(|k| (k, U256::ZERO)).collect(),
                StateKind::Map2 => {
                    let d1 = g.domain(s.keys[1]);
                    g.domain(s.keys[0]).into_iter().flat_map(|a| d1.iter().map(move |b| (a, *b))).collect()
                }
            };
            for (k0, k1) in keys {
                let k = Key { state: i as u8, k0, k1 };
                if s.ext {
                    if s.kind != StateKind::Map2 {
                        g.externs.push(k);
                    }
                } else {
                    g.cells.push(k);
                }
            }
        }
        g
    }

    fn domain(&self, ty: Ty) -> Vec<U256> {
        match ty {
            Ty::Address => self.universe.clone(),
            Ty::Bytes32 => {
                let mut v = vec![U256::ZERO];
                for c in &self.prog.consts {
                    if c.ty == Ty::Bytes32 && !v.contains(&c.value) {
                        v.push(c.value);
                    }
                }
                v
            }
            Ty::U64 => (0..3).map(small).collect(),
            Ty::U256 => vec![U256::ZERO],
        }
    }

    fn arg(&self, rng: &mut Rng, ty: Ty, it: &Interp) -> U256 {
        match ty {
            Ty::Address => self.universe[rng.below(self.universe.len())],
            Ty::Bytes32 => {
                let d = self.domain(Ty::Bytes32);
                d[rng.below(d.len())]
            }
            Ty::U64 => small(rng.below(4) as u64),
            Ty::U256 => match rng.below(10) {
                0 => U256::ZERO,
                1 => small(1),
                2 => small(rng.next() % 1000),
                3 => small(rng.next() % 10_000_000),
                4 | 5 => it.state.get(&self.cells[rng.below(self.cells.len())]),
                6 => MAX,
                7 => MAX_U128,
                8 => small(rng.next()),
                _ => U256([rng.next(), rng.next(), rng.next(), rng.next()]),
            },
        }
    }

    fn values(&self, it: &Interp) -> Vec<U256> {
        self.cells.iter().map(|k| it.state.get(k)).collect()
    }

    /// A trace of steps steps; returns it and the number of OP steps.
    fn trace(&self, seed: u64, steps: usize, m: Mutate) -> (Vec<u8>, usize) {
        let prog = self.prog;
        let mut rng = Rng(seed);
        let mut it = Interp::new(prog);
        let mut tr = Trace::default();
        tr.0.extend_from_slice(b"TLORTRC1");
        tr.frame(1, &[small(15), small(4)]);
        let mut reply = vec![self.universe[5]];
        reply.extend_from_slice(&self.universe);
        tr.frame(0, &reply);
        // Genesis: funded actors, a cap, actor 0 admin and issuer.
        let st = |n: &str| prog.states.iter().position(|s| s.name == n).map(|i| i as u8);
        let cst = |n: &str| prog.consts.iter().find(|c| c.name == n).map(|c| c.value);
        if let Some(s) = st("supply_cap") {
            it.state.put(Key::scalar(s), MAX_U128);
        }
        if let (Some(b), Some(t)) = (st("balance"), st("total_supply")) {
            for a in &self.universe[..4] {
                it.state.put(Key { state: b, k0: *a, k1: U256::ZERO }, small(1_000_000));
            }
            it.state.put(Key::scalar(t), small(4_000_000));
        }
        if let Some(r) = st("roles") {
            for role in [cst("DEFAULT_ADMIN_ROLE"), cst("ISSUER_ROLE")].into_iter().flatten() {
                it.state.put(Key { state: r, k0: self.universe[0], k1: role }, small(1));
            }
        }
        let list: Vec<U256> =
            self.cells.iter().flat_map(|k| [name(&prog.states[k.state as usize].name), k.k0, k.k1]).collect();
        tr.frame(3, &list);
        tr.frame(0, &self.values(&it));
        let mut ops = 0;
        for step in 0..steps {
            if step % 50 == 49 {
                // ENV: the reference changed a cell outside any op.
                tr.frame(5, &[name("create"), small(1), U256::ZERO, U256::ZERO]);
                tr.frame(0, &[]);
                let k = self.cells[rng.below(self.cells.len())];
                if !prog.states[k.state as usize].boolean {
                    it.state.put(k, small(rng.next() % 5000));
                }
                tr.frame(3, &[]);
                tr.frame(0, &self.values(&it));
                continue;
            }
            let mut ext = Vec::new();
            for k in &self.externs {
                let s = &prog.states[k.state as usize];
                let v = if s.boolean { small(rng.next() & 1) } else { small(rng.next() % (1 << 32)) };
                it.state.put(*k, v);
                ext.extend_from_slice(&[name(&s.name), k.k0, v]);
            }
            tr.frame(4, &[]);
            tr.frame(0, &ext);
            let op = rng.below(prog.ops.len());
            let args: Vec<U256> = prog.ops[op].params.iter().map(|p| self.arg(&mut rng, p.ty, &it)).collect();
            let mut req = vec![name(&prog.ops[op].name)];
            req.extend_from_slice(&args);
            tr.frame(2, &req);
            let out = it.call(op, &args);
            let reverted = match out {
                Outcome::Ok => None,
                Outcome::Revert(r) => Some(name(r)),
                Outcome::Fault(f) => panic!("step {step}: {} faults ({f}) in a checked program", prog.ops[op].name),
            };
            let reverted = if m.flip == Some(step) {
                match reverted {
                    None => Some(name("Mutated")),
                    Some(_) => None,
                }
            } else {
                reverted
            };
            match reverted {
                None => tr.frame(0, &[]),
                Some(r) => tr.frame(1, &[r]),
            }
            let mut vals = self.values(&it);
            if m.cell == Some(step) {
                let c = rng.below(vals.len());
                vals[c].0[0] ^= 1;
                it.state.put(self.cells[c], vals[c]);
            }
            tr.frame(3, &[]);
            tr.frame(0, &vals);
            ops += 1;
        }
        (tr.0, ops)
    }
}

fn tmp(name: &str) -> PathBuf {
    std::env::temp_dir().join(format!("tl0-oracle-{}-{name}", std::process::id()))
}

/// The pre-extern tip20_core.tl (6 ops), which the tl0 parser accepts.
const CORE_BASE: &str = "src-tl/oracle/testdata/tip20_core_base.tl";

fn write_trace(prog_path: &str, tag: &str, seed: u64, steps: usize, m: Mutate) -> (PathBuf, usize) {
    let src = std::fs::read_to_string(root().join(prog_path)).unwrap();
    let prog = parse(&src).unwrap_or_else(|d| panic!("{prog_path}: {d}"));
    let (bytes, ops) = Gen::new(&prog).trace(seed, steps, m);
    let path = tmp(&format!("{tag}.trc"));
    std::fs::write(&path, bytes).unwrap();
    (path, ops)
}

#[test]
fn faithful_trace_replays_with_no_divergence() {
    let steps = 400;
    let (trace, ops) = write_trace(CORE_BASE, "faithful", 0x7e57_0001, steps, Mutate::default());
    let (code, out) = replay(&root().join(CORE_BASE), &trace);
    eprintln!("{out}");
    assert_eq!(code, 0, "{out}");
    let want = format!("replay: {ops} ops, {ops} matched, 0 divergences (0 cells)");
    assert!(out.lines().any(|l| l == want), "want {want:?}:\n{out}");
    assert!(out.starts_with("stats 6 12 17 68\n"), "{out}");
    let _ = std::fs::remove_file(trace);
}

#[test]
fn several_seeds_replay_with_no_divergence() {
    for seed in 1..6u64 {
        let (trace, ops) = write_trace(CORE_BASE, &format!("seed{seed}"), seed * 0x1234_5678, 300, Mutate::default());
        let (code, out) = replay(&root().join(CORE_BASE), &trace);
        assert_eq!(code, 0, "seed {seed}:\n{out}");
        assert!(out.contains(&format!("replay: {ops} ops, {ops} matched, 0 divergences")), "{out}");
        let _ = std::fs::remove_file(trace);
    }
}

#[test]
fn mutated_trace_reports_both_divergences() {
    let m = Mutate { flip: Some(123), cell: Some(201) };
    let (trace, ops) = write_trace(CORE_BASE, "mutated", 0x7e57_0001, 400, m);
    let (code, out) = replay(&root().join(CORE_BASE), &trace);
    eprintln!("{out}");
    assert_eq!(code, 1, "{out}");
    let want = format!("replay: {ops} ops, {} matched, 2 divergences (1 cells)", ops - 2);
    assert!(out.lines().any(|l| l == want), "want {want:?}:\n{out}");
    let divs: Vec<&str> = out.lines().filter(|l| l.starts_with("divergence")).collect();
    assert_eq!(divs.len(), 2, "{out}");
    assert!(divs[0].starts_with("divergence step 123 op ") && divs[0].contains(" outcome tl "), "{}", divs[0]);
    assert!(divs[1].starts_with("divergence step 201 op ") && divs[1].contains(" cell "), "{}", divs[1]);
    let _ = std::fs::remove_file(trace);
}

/// examples/tip20.tl (bool, extern, bytes32 and u64 keys, constants, cell
/// keys, guards): a faithful trace replays with no divergence.
#[test]
fn tip20_trace_from_the_rust_interpreter() {
    // (The generator's ENV writes can break tip20_core.tl's invariants so
    // that the Rust interpreter faults; tip20.tl's trace stays valid.)
    for (path, tag, seed) in [("examples/tip20.tl", "tip20", 0x7e57_0020), ("examples/tip20.tl", "tip20b", 0x7e57_0023)]
    {
        let (trace, ops) = write_trace(path, tag, seed, 400, Mutate::default());
        let (code, out) = replay(&root().join(path), &trace);
        assert_eq!(code, 0, "{path}:\n{out}");
        assert!(out.contains(&format!("replay: {ops} ops, {ops} matched, 0 divergences")), "{path}:\n{out}");
        let _ = std::fs::remove_file(trace);
    }
}

/// examples/tip20.tl: a mutated trace reports both divergences.
#[test]
fn tip20_mutated_trace_reports_both_divergences() {
    let m = Mutate { flip: Some(123), cell: Some(201) };
    let (trace, ops) = write_trace("examples/tip20.tl", "tip20-mutated", 0x7e57_0022, 400, m);
    let (code, out) = replay(&root().join("examples/tip20.tl"), &trace);
    assert_eq!(code, 1, "{out}");
    let want = format!("replay: {ops} ops, {} matched, 2 divergences (1 cells)", ops - 2);
    assert!(out.lines().any(|l| l == want), "want {want:?}:\n{out}");
    let _ = std::fs::remove_file(trace);
}

/// Traces recorded from Tempo's reference with tl-oracle record.
#[test]
fn recorded_reference_traces() {
    let dir = std::env::var_os("TL_ORACLE_TRACES").map(PathBuf::from).unwrap_or_else(|| {
        PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("pyramid-workspace/oracle-traces")
    });
    let Ok(rd) = std::fs::read_dir(&dir) else {
        eprintln!("skip: no {}", dir.display());
        return;
    };
    let mut traces: Vec<PathBuf> =
        rd.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| p.extension().is_some_and(|x| x == "trc")).collect();
    traces.sort();
    for t in traces {
        // The framing is PROTOCOL.md's whatever the parser takes.
        let (code, out) = run("--scan".as_ref(), &t);
        eprintln!("{}: {}", t.display(), out.trim());
        assert!(
            code == 0 && out.starts_with("scan: "),
            "{}:
{out}",
            t.display()
        );
        let (code, out) = replay(&root().join("examples/tip20.tl"), &t);
        let last = out.lines().last().unwrap_or("");
        eprintln!("{}: exit {code}: {last}", t.display());
        assert!(code == 0 || code == 1, "{}:\n{out}", t.display());
    }
}

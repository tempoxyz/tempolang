//! Deterministic simulation, run from tl0: src-tl/dst/*.tl is the DST. A
//! seeded SplitMix64 draws long random operation sequences; each op runs
//! through the tl0 interpreter (src-tl/interp.tl, the executable spec) and
//! the x86-64 code src-tl/gen.tl compiles from the same source in the same
//! process, and after every op the outcomes (ok, or the same revert), every
//! state cell and every invariant must agree. The DST checks its own
//! non-vacuity. This file only builds it with stage0 (tlc build0) and runs
//! it; the one Rust cross-check left pins its random stream to the Rust
//! interpreter's until that is deleted. The seed alone replays a run:
//!
//!   TL_SEED=0x5eed0007 cargo test --release --test dst       one seed
//!   TL_SEEDS=256 TL_OPS=50000 cargo test --release --test dst  more seeds, longer runs
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

mod common;

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use common::{Pair, Rng, Trace, env_u64};

use tempolang::ast::{Atom, CmpOp, Expr, ExprId, KeyRef, Op, Program, StateKind, StmtKind, Ty};
use tempolang::exec::PoolCells;
use tempolang::interp::{Interp, Key, Outcome, State};
use tempolang::num::U256;
use tempolang::parse::parse;

const BASE: &str = include_str!("../examples/tip20_core.tl");
const TIP20: &str = include_str!("../examples/tip20.tl");
const COVER: &str = include_str!("cover.tl");
const ROOT: &str = env!("CARGO_MANIFEST_DIR");

/// tlc build0 of the tl0 DST into its own directory; gen_tl replaces
/// src-tl/gen.tl's text (a mutant) when given.
fn build_dst(tag: &str, gen_tl: Option<String>) -> PathBuf {
    let root = Path::new(ROOT);
    let dir = std::env::temp_dir().join(format!("tl-dst-tl0-{}-{tag}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut files: Vec<PathBuf> = ["rt", "u256", "num", "lex", "parse", "interp", "x86", "gen"]
        .iter()
        .map(|f| root.join(format!("src-tl/{f}.tl")))
        .collect();
    if let Some(text) = gen_tl {
        files[7] = dir.join("gen.tl");
        std::fs::write(&files[7], text).unwrap();
    }
    files.extend(
        ["rng", "store", "native", "modes", "main", "stdin"].iter().map(|f| root.join(format!("src-tl/dst/{f}.tl"))),
    );
    let exe = dir.join("dst");
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").args(&files).arg("-o").arg(&exe).output().unwrap();
    assert!(out.status.success(), "tlc build0 dst: {}", String::from_utf8_lossy(&out.stderr));
    exe
}

fn tl0_dst() -> &'static Path {
    static EXE: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();
    EXE.get_or_init(|| build_dst("main", None))
}

/// Run a tl0 DST on a program: (exit code, stdout).
fn run(exe: &Path, program: &str, args: &[String]) -> (Option<i32>, String) {
    let mut tries = 0;
    let mut child = loop {
        match Command::new(exe).args(args).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn() {
            Err(e) if e.kind() == std::io::ErrorKind::ExecutableFileBusy && tries < 100 => {
                tries += 1;
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            r => break r.unwrap(),
        }
    };
    let mut pipe = child.stdin.take().unwrap();
    let data = program.as_bytes().to_vec();
    let feeder = std::thread::spawn(move || {
        let _ = pipe.write_all(&data);
    });
    let out = child.wait_with_output().unwrap();
    feeder.join().unwrap();
    (out.status.code(), String::from_utf8(out.stdout).unwrap())
}

fn seeds_args(first: u64, n_seeds: u64, n_ops: u64) -> Vec<String> {
    vec![format!("{first:#x}"), n_seeds.to_string(), n_ops.to_string()]
}

#[test]
fn dst_interpreter_and_native_code_agree() {
    let one = env_u64("TL_SEED");
    let first = one.unwrap_or(0x5eed0001);
    let n_seeds = if one.is_some() { 1 } else { env_u64("TL_SEEDS").unwrap_or(32) };
    let n_ops = env_u64("TL_OPS").unwrap_or(40_000);
    let (code, out) = run(tl0_dst(), BASE, &seeds_args(first, n_seeds, n_ops));
    eprintln!("dst (tl0): {n_seeds} seed(s) from {first:#x}, {n_ops} ops each\n{out}");
    assert_eq!(code, Some(0), "tl0 dst failed:\n{out}");
}

/// The tl0 DST on the full TIP-20 (examples/tip20.tl): roles, policies,
/// pause, externs and bytes32/u64 keys.
#[test]
fn dst_tip20_interpreter_and_native_code_agree() {
    let one = env_u64("TL_SEED");
    let first = one.unwrap_or(0x5eed0001);
    let n_seeds = if one.is_some() { 1 } else { env_u64("TL_SEEDS").unwrap_or(32) };
    let n_ops = env_u64("TL_OPS").unwrap_or(40_000);
    let (code, out) = run(tl0_dst(), TIP20, &seeds_args(first, n_seeds, n_ops));
    eprintln!("dst (tl0): tip20.tl: {n_seeds} seed(s) from {first:#x}, {n_ops} ops each\n{out}");
    assert_eq!(code, Some(0), "tl0 dst on tip20.tl failed:\n{out}");
}

fn mode_args(first: u64, n_seeds: u64, n_ops: u64, mode: u64) -> Vec<String> {
    let mut a = seeds_args(first, n_seeds, n_ops);
    a.push(mode.to_string());
    a
}

/// native_cover in tl0 (mode 4): tests/cover.tl uses every construct the
/// backend emits; native_cover.rs's value distribution and address pool,
/// every op succeeds somewhere and 13 distinct requires fire (all but
/// set_range Never and bump Full, which cannot).
#[test]
fn native_cover_in_tl0() {
    let n_seeds = env_u64("TL_SEEDS").unwrap_or(8);
    let n_ops = env_u64("TL_OPS").unwrap_or(40_000);
    let (code, out) = run(tl0_dst(), COVER, &mode_args(0, n_seeds, n_ops, 4));
    eprintln!(
        "native_cover (tl0):
{out}"
    );
    assert_eq!(
        code,
        Some(0),
        "tl0 dst on cover.tl failed:
{out}"
    );
    assert!(out.contains("distinct reverts 13 never ok 0"), "{out}");
}

/// The generator modes (1 extreme and near values in high limbs, 2 args
/// steered by each op's requires, 3 a mix) on both programs.
#[test]
fn dst_generator_modes_agree() {
    for (name, prog) in [("tip20_core", BASE), ("cover", COVER)] {
        for mode in 1..=3 {
            let (code, out) = run(tl0_dst(), prog, &mode_args(0x5eed0001, 4, 20_000, mode));
            assert_eq!(
                code,
                Some(0),
                "{name} mode {mode}:
{out}"
            );
        }
    }
}

/// A let declared in a branch the path skips reads 0 in native code too
/// (the let-slot miscompile tempolang#1's review found): the tl0 DST passes
/// on the regression program, and fails with gen.tl's prologue zeroing
/// removed.
#[test]
fn dst_a_let_in_a_skipped_branch_reads_zero() {
    let src = "ledger stale;
state bal: map[address] u256;
state total: u256;
invariant cap: total <= max_u128;
invariant conserve: sum(bal) == total;
op scribble(x: u256) {
    let a = x;
    let b = a;
    require b <= max_u256 else Never;
}
op f(to: address, x: u256) {
    require x <= max_u128 - total else Big;
    if x > 0 {
        let y = x;
    }
    bal[to] += y;
    total += y;
}
";
    let (code, out) = run(tl0_dst(), src, &seeds_args(1, 4, 5_000));
    assert_eq!(code, Some(0), "{out}");
    let gen_tl = std::fs::read_to_string(Path::new(ROOT).join("src-tl/gen.tl")).unwrap();
    let anchor = "    if op_nl[o] != 0 {
        asm_xor_eax_eax();";
    assert_eq!(gen_tl.matches(anchor).count(), 1);
    let exe = build_dst(
        "stale",
        Some(gen_tl.replace(
            anchor,
            "    if 0 {
        asm_xor_eax_eax();",
        )),
    );
    let (code, out) = run(&exe, src, &seeds_args(1, 1, 5_000));
    assert_eq!(code, Some(1), "{out}");
    assert!(out.contains("cells differ after op f"), "{out}");
}

#[test]
fn dst_a_seed_replays_exactly() {
    let a = run(tl0_dst(), BASE, &seeds_args(0xdecaf, 1, 5_000));
    let b = run(tl0_dst(), BASE, &seeds_args(0xdecaf, 1, 5_000));
    assert_eq!(a.0, Some(0));
    assert_eq!(a, b);
    let c = run(tl0_dst(), BASE, &seeds_args(0xdecaf + 1, 1, 5_000));
    assert_ne!(a.1.lines().next(), c.1.lines().next());
}

/// A miscompile (gen.tl storing only three limbs of a result) makes the
/// native state differ from the tl0 interpreter's; the DST names the seed
/// and the op.
#[test]
fn dst_reports_a_miscompile_with_its_seed() {
    let gen_tl = std::fs::read_to_string(Path::new(ROOT).join("src-tl/gen.tl")).unwrap();
    let anchor = "while i < 4 fuel 4 {\n        if kind == G_FRAME {";
    assert_eq!(gen_tl.matches(anchor).count(), 1);
    let exe = build_dst("mutant", Some(gen_tl.replace(anchor, "while i < 3 fuel 4 {\n        if kind == G_FRAME {")));
    let (code, out) = run(&exe, BASE, &seeds_args(0x5eed0001, 1, 1000));
    assert_eq!(code, Some(1), "{out}");
    assert!(out.starts_with("DST FAILURE seed=0x5eed0001 op#"), "{out}");
}

/// fuzz_native in tl0 (src-tl/dst/fuzz.tl): random programs from
/// src-tl/tests/lib/progs.tl, the ops check.tl accepts compiled by gen.tl, then
/// random calls from random states satisfying the invariants, through the
/// tl0 interpreter and the native code.
#[test]
fn fuzz_native_in_tl0() {
    let root = Path::new(ROOT);
    let dir = std::env::temp_dir().join(format!("tl-dst-tl0-{}-fuzz", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut files: Vec<PathBuf> = ["rt", "u256", "num", "lex", "parse", "prover", "check", "interp", "x86", "gen"]
        .iter()
        .map(|f| root.join(format!("src-tl/{f}.tl")))
        .collect();
    files.extend(
        ["dst/rng", "dst/store", "dst/native", "tests/lib/progs", "dst/fuzz"]
            .iter()
            .map(|f| root.join(format!("src-tl/{f}.tl"))),
    );
    let exe = dir.join("fuzz");
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").args(&files).arg("-o").arg(&exe).output().unwrap();
    assert!(out.status.success(), "tlc build0 fuzz: {}", String::from_utf8_lossy(&out.stderr));
    let seed = env_u64("TL_NATIVE_SEED").unwrap_or(0x0a717e5e);
    let programs = env_u64("TL_NATIVE_PROGRAMS").unwrap_or(200);
    let (code, out) = run(&exe, "", &[format!("{seed:#x}"), programs.to_string()]);
    eprintln!("{out}");
    assert_eq!(
        code,
        Some(0),
        "fuzz_native (tl0) failed:
{out}"
    );
    assert!(out.contains("miscompiles 0") && !out.contains("fuzzed 0 "), "{out}");
}

// ---- the Rust DST (the Rust interpreter against the Rust backend), the
// reference the tl0 DST must match, until the Rust compiler is deleted ----
const FEES: &str = include_str!("../examples/fees.tl");

/// A small key pool so from == to and other aliasing happen often. Its first
/// ADDRS entries are addresses (0, a TIP-20-prefixed address and the largest
/// address among them; 0..=3 double as u64 policy ids); then the role ids,
/// so every key value an op can reach (arguments, constants, role_admins
/// entries) is in the pool. DEFAULT_ADMIN_ROLE is 0, pool[0].
fn pool() -> Vec<U256> {
    let mut p = vec![
        U256::ZERO,
        U256::from_u64(1),
        U256::from_u64(2),
        U256::from_u64(3),
        U256::parse("0x20c0000000000000000000000000000000000001").unwrap(),
        U256::MAX_ADDRESS,
    ];
    p.extend(ROLE_IDS.iter().map(|h| U256::parse(h).unwrap()));
    p
}

const ADDRS: usize = 6;
/// The u64 policy ids: pool[0..U64S].
const U64S: usize = 4;
const ROLE_IDS: [&str; 6] = [
    "0x139c2898040ef16910dc9f44dc697df79363da767d8bc92f2e310312b816e46d", // PAUSE_ROLE
    "0x265b220c5a8891efdd9e1b1b7fa72f257bd5169f8d87e319cf3dad6ff52b94ae", // UNPAUSE_ROLE
    "0x114e74f6ea3bd819998f78687bfcb11b140da08e9b7d222fa9c1f1ba1f2aa122", // ISSUER_ROLE
    "0x7408fdc0d31c7bcb349eab611f5d1168acd4303574993f8cdc98b1cd18c41cae", // BURN_BLOCKED_ROLE
    "0x39f6ee57cf2acaf8eab1056c2dcc3068f1f3d6a61e4777cf2bfdad7b1df90a27", // BURN_AT_ROLE
    "0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff", // UNGRANTABLE_ROLE
];
/// UNGRANTABLE_ROLE's pool index.
const UNGRANTABLE: usize = ADDRS + 5;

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
    per_op_ok: [u64; 32],
    per_op_revert: [u64; 32],
}

impl Stats {
    fn add(&mut self, b: &Stats) {
        self.ops += b.ops;
        self.ok += b.ok;
        self.reverts += b.reverts;
        self.alias_ok += b.alias_ok;
        self.infinite_allowance_ok += b.infinite_allowance_ok;
        self.zero_amount_ok += b.zero_amount_ok;
        for i in 0..32 {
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

fn interesting(r: &mut Rng, prog: &Program, interp: &Interp, pool: &[U256]) -> U256 {
    let existing = {
        let v = r.below(prog.states.len());
        let kind = prog.states[v].kind;
        let k0 = if kind == StateKind::Scalar { U256::ZERO } else { pool[r.below(pool.len())] };
        let k1 = if kind == StateKind::Map2 { pool[r.below(pool.len())] } else { U256::ZERO };
        interp.state.get(&Key { state: v as u8, k0, k1 })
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
    if r.boolean() { pool[r.below(3)] } else { pool[r.below(ADDRS)] }
}

/// A role id: DEFAULT_ADMIN_ROLE (0), a named role, UNGRANTABLE_ROLE, or an
/// unnamed small id.
fn role(r: &mut Rng, pool: &[U256]) -> U256 {
    match r.below(8) {
        0 | 1 => pool[0],
        2 => pool[1 + r.below(2)],
        _ => pool[ADDRS + r.below(ROLE_IDS.len())],
    }
}

/// Write one cell on both sides: the environment, not an operation. A
/// scalar lives at [0][0] (key 0, 0) and a map[k] v at [a][0] (key k, 0).
fn put_at(pair: &mut Pair, state: u8, a: usize, b: usize, v: U256) {
    let kind = pair.prog.states[state as usize].kind;
    let (a, b) = match kind {
        StateKind::Scalar => (0, 0),
        StateKind::Map1 => (a, 0),
        StateKind::Map2 => (a, b),
    };
    let k0 = if kind == StateKind::Scalar { U256::ZERO } else { pair.store.pool[a] };
    let k1 = if kind == StateKind::Map2 { pair.store.pool[b] } else { U256::ZERO };
    pair.interp.state.put(Key { state, k0, k1 }, v);
    pair.store.set(state, a, b, v);
}

/// Token initialization (TIP20Setup and initialize_roles): the admin and
/// every named role, given to pool addresses 1 and 2, and UNGRANTABLE_ROLE
/// made its own admin role.
fn init_roles(prog: &Program, pair: &mut Pair) {
    let Some(roles) = prog.state("roles") else { return };
    // (address, pool index of the role id): DEFAULT_ADMIN_ROLE is pool[0].
    let grants: [(usize, usize); 7] =
        [(1, 0), (1, ADDRS + 2), (2, ADDRS + 2), (2, ADDRS), (1, ADDRS + 1), (1, ADDRS + 3), (2, ADDRS + 4)];
    for (a, role) in grants {
        put_at(pair, roles as u8, a, role, U256::ONE);
    }
    if let Some(admins) = prog.state("role_admins") {
        // Every named role administered by DEFAULT_ADMIN_ROLE, as at setup.
        for role in ADDRS..UNGRANTABLE {
            put_at(pair, admins as u8, role, 0, U256::ZERO);
        }
        let v = pair.store.pool[UNGRANTABLE];
        put_at(pair, admins as u8, UNGRANTABLE, 0, v);
    }
}

/// The token's own address (the const TOKEN or SELF where the program has one).
fn self_index(prog: &Program, pool: &[U256]) -> usize {
    let me = prog
        .consts
        .iter()
        .find(|c| c.name == "TOKEN" || c.name == "SELF")
        .map_or_else(|| U256::parse("0x20c0000000000000000000000000000000000001").unwrap(), |c| c.value);
    pool.iter().position(|p| *p == me).unwrap_or(4)
}

/// Token creation: a supply cap (the largest, a random u128 or a small
/// one), and, where the program models frozen legacy rewards, some reward
/// balances and the token's own balance that pays them, minted at creation
/// so sum(balance) == total_supply <= supply_cap still holds.
fn init_token(prog: &Program, pair: &mut Pair, r: &mut Rng) {
    let Some(cap) = prog.state("supply_cap") else { return };
    let cap_value = match r.below(4) {
        0 | 1 => U256::MAX_U128,
        2 => r.u128(),
        _ => U256::from_u64(r.next() >> 16),
    };
    put_at(pair, cap as u8, 0, 0, cap_value);
    let (Some(rewards), Some(balance), Some(supply)) =
        (prog.state("reward_balance"), prog.state("balance"), prog.state("total_supply"))
    else {
        return;
    };
    for a in 1..ADDRS {
        let v = if r.boolean() { U256::from_u64(r.next() >> 24) } else { U256::ZERO };
        put_at(pair, rewards as u8, a, 0, v);
    }
    let me = self_index(prog, &pair.store.pool);
    let x = U256::from_u64(r.next() >> 20).min(cap_value);
    put_at(pair, balance as u8, me, 0, x);
    put_at(pair, supply as u8, 0, 0, x);
}

/// A verdict that names something wrong (an invalid or too-long input, a
/// protected, retired or reserved account, a cycle) holds rarely; any other extern bool
/// (may_*, valid_*, a signature check) mostly holds.
fn negative(name: &str) -> bool {
    ["invalid", "protected", "retired", "reserved", "cycles", "too_long", "paused", "fails", "no_hop", "exceeded"]
        .iter()
        .any(|w| name.contains(w))
}

/// Redraw every extern cell from the environment: TIP-403 verdicts mostly
/// allow, the protected set is mostly empty. invalid_recipient is the
/// reference's own predicate: the zero address and the TIP-20-prefixed one.
/// block_timestamp is drawn near a fixed base, so deadlines both pass and
/// expire; any other extern value is a pool entry, so it can serve as a key.
fn redraw_externs(prog: &Program, pair: &mut Pair, r: &mut Rng) {
    let n = pair.store.pool.len();
    let me = pair.store.pool[self_index(prog, &pair.store.pool)];
    for (st, s) in prog.states.iter().enumerate() {
        if !s.ext {
            continue;
        }
        let (na, nb) = match s.kind {
            StateKind::Scalar => (1, 1),
            StateKind::Map1 => (n, 1),
            StateKind::Map2 => (n, n),
        };
        for a in 0..na {
            for b in 0..nb {
                let v = if s.name == "invalid_recipient" {
                    let addr = pair.store.pool[a];
                    U256::from_u64((addr.is_zero() || addr == me) as u64)
                } else if s.boolean {
                    let hit = if negative(&s.name) { r.below(8) == 0 } else { r.below(4) != 0 };
                    U256::from_u64(hit as u64)
                } else if s.name.contains("timestamp") {
                    U256::from_u64(1_000_000 + r.below(16) as u64)
                } else if s.bytes32 {
                    pair.store.pool[(0..3).chain(ADDRS..n).nth(r.below(3 + n - ADDRS)).unwrap()]
                } else {
                    pair.store.pool[r.below(ADDRS)]
                };
                put_at(pair, st as u8, a, b, v);
            }
        }
    }
}

/// An op's draw weight: ops that undo setup (pausing, dropping roles) are
/// drawn less often than the ones that restore it, so the token spends most
/// of the run unpaused with its roles held and supply ops can succeed.
fn weight(name: &str) -> usize {
    match name {
        "pause" | "renounce_role" | "set_role_admin" => 1,
        "revoke_role" | "set_supply_cap" => 2,
        _ => 4,
    }
}

fn draw_op(r: &mut Rng, prog: &Program) -> usize {
    let total: usize = prog.ops.iter().map(|o| weight(&o.name)).sum();
    let mut x = r.below(total);
    for (i, o) in prog.ops.iter().enumerate() {
        let w = weight(&o.name);
        if x < w {
            return i;
        }
        x -= w;
    }
    unreachable!()
}

fn key_value(prog: &Program, st: &State, k: KeyRef, args: &[U256]) -> U256 {
    match k {
        KeyRef::None => U256::ZERO,
        KeyRef::Param(p) => args[p as usize],
        KeyRef::Const(c) => prog.consts[c as usize].value,
        KeyRef::Cell { state, key } => st.get(&Key { state, k0: args[key as usize], k1: U256::ZERO }),
    }
}

/// An expression's value against the interpreter's state; None where it
/// cannot be known before the op runs (a let) or would fault.
fn eval(prog: &Program, st: &State, id: ExprId, args: &[U256]) -> Option<U256> {
    Some(match prog.exprs[id as usize] {
        Expr::Lit(v) => v,
        Expr::Param(p) => args[p as usize],
        Expr::Local(_) => return None,
        Expr::Scalar(s) => st.get(&Key::scalar(s)),
        Expr::Map(m) => {
            st.get(&Key { state: m.state, k0: key_value(prog, st, m.k0, args), k1: key_value(prog, st, m.k1, args) })
        }
        Expr::Add(l, r) => eval(prog, st, l, args)?.checked_add(eval(prog, st, r, args)?)?,
        Expr::Sub(l, r) => eval(prog, st, l, args)?.checked_sub(eval(prog, st, r, args)?)?,
        Expr::Sum(_) => return None,
    })
}

fn key_mentions(k: KeyRef, p: u8) -> bool {
    matches!(k, KeyRef::Param(q) | KeyRef::Cell { key: q, .. } if q == p)
}

fn expr_mentions(prog: &Program, id: ExprId, p: u8) -> bool {
    match prog.exprs[id as usize] {
        Expr::Param(q) => q == p,
        Expr::Map(m) => key_mentions(m.k0, p) || key_mentions(m.k1, p),
        Expr::Add(l, r) | Expr::Sub(l, r) => expr_mentions(prog, l, p) || expr_mentions(prog, r, p),
        Expr::Lit(_) | Expr::Local(_) | Expr::Scalar(_) | Expr::Sum(_) => false,
    }
}

fn atom_mentions(prog: &Program, a: &Atom, p: u8) -> bool {
    match *a {
        Atom::Addr { a, b, .. } => a == p || b == p,
        Atom::Cmp { l, r, .. } => expr_mentions(prog, l, p) || expr_mentions(prog, r, p),
    }
}

/// A bound on a u256 parameter: (parameter, upper, strict, the other side).
/// amount <= balance[sender] is an upper bound, block_timestamp <= deadline
/// a lower one.
fn bound(prog: &Program, op: &Op, a: &Atom) -> Option<(u8, bool, bool, ExprId)> {
    let Atom::Cmp { op: cmp, l, r } = *a else { return None };
    let is_u256 = |id: ExprId| match prog.exprs[id as usize] {
        Expr::Param(q) if op.params[q as usize].ty == Ty::U256 => Some(q),
        _ => None,
    };
    if let Some(q) = is_u256(l) {
        return match cmp {
            CmpOp::Le => Some((q, true, false, r)),
            CmpOp::Lt => Some((q, true, true, r)),
            CmpOp::Ge => Some((q, false, false, r)),
            CmpOp::Gt => Some((q, false, true, r)),
            _ => None,
        };
    }
    let q = is_u256(r)?;
    match cmp {
        CmpOp::Le => Some((q, false, false, l)),
        CmpOp::Lt => Some((q, false, true, l)),
        CmpOp::Ge => Some((q, true, false, l)),
        CmpOp::Gt => Some((q, true, true, l)),
        _ => None,
    }
}

/// Whether a require would pass, reading a bound on a u256 argument as
/// "there is room" (its upper side is nonzero); the argument itself is
/// picked afterwards.
fn passes_with_room(prog: &Program, st: &State, op: &Op, cond: &[Atom], args: &[U256]) -> bool {
    cond.iter().all(|a| {
        if let Some((_, upper, _, e)) = bound(prog, op, a) {
            return !upper || eval(prog, st, e, args).is_some_and(|v| !v.is_zero());
        }
        match *a {
            Atom::Addr { eq, a, b } => (args[a as usize] == args[b as usize]) == eq,
            Atom::Cmp { op, l, r } => match (eval(prog, st, l, args), eval(prog, st, r, args)) {
                (Some(l), Some(r)) => op.holds(l, r),
                _ => false,
            },
        }
    })
}

fn requires(op: &Op) -> impl Iterator<Item = &[Atom]> {
    op.body.iter().filter_map(|s| match &s.kind {
        StmtKind::Require { cond, .. } => Some(cond.as_slice()),
        _ => None,
    })
}

fn half(v: U256) -> U256 {
    let l = v.0;
    U256([l[0] >> 1 | l[1] << 63, l[1] >> 1 | l[2] << 63, l[2] >> 1 | l[3] << 63, l[3] >> 1])
}

fn and(a: U256, b: U256) -> U256 {
    U256([a.0[0] & b.0[0], a.0[1] & b.0[1], a.0[2] & b.0[2], a.0[3] & b.0[3]])
}

/// Steer an op's arguments toward success most of the time, from its own
/// requires: each key argument (an address, policy id or role) is, three
/// times in four, one that passes every require naming it (the sender holds
/// the role, the recipient is valid and allowed, the owner has a balance and
/// an allowance); each bounded u256 argument (an amount, a deadline) is,
/// five times in eight, picked at or around its bound. The rest stay as
/// drawn, so every require still fails somewhere.
fn steer(prog: &Program, st: &State, op: &Op, pool: &[U256], args: &mut [U256], r: &mut Rng) {
    let keep: Vec<bool> = op.params.iter().map(|_| r.below(4) == 0).collect();
    for _pass in 0..2 {
        for (p, param) in op.params.iter().enumerate() {
            let domain: Vec<usize> = match param.ty {
                Ty::Address => (0..ADDRS).collect(),
                Ty::U64 => (0..U64S).collect(),
                Ty::Bytes32 => (0..3).chain(ADDRS..pool.len()).collect(),
                Ty::U256 => continue,
            };
            if keep[p] {
                continue;
            }
            let conds: Vec<&[Atom]> =
                requires(op).filter(|c| c.iter().any(|a| atom_mentions(prog, a, p as u8))).collect();
            if conds.is_empty() {
                continue;
            }
            let mut trial = args.to_vec();
            let good: Vec<usize> = domain
                .into_iter()
                .filter(|&x| {
                    trial[p] = pool[x];
                    conds.iter().all(|c| passes_with_room(prog, st, op, c, &trial))
                })
                .collect();
            if !good.is_empty() {
                args[p] = pool[good[r.below(good.len())]];
            }
        }
    }
    for (q, param) in op.params.iter().enumerate() {
        if param.ty != Ty::U256 || r.below(8) >= 5 {
            continue;
        }
        let (mut hi, mut lo): (Option<U256>, Option<U256>) = (None, None);
        for c in requires(op) {
            for a in c {
                let Some((b, upper, strict, e)) = bound(prog, op, a) else { continue };
                if b as usize != q {
                    continue;
                }
                let Some(v) = eval(prog, st, e, args) else { continue };
                if upper {
                    let v = if strict { v.wrapping_sub(U256::ONE) } else { v };
                    hi = Some(hi.map_or(v, |h| h.min(v)));
                } else {
                    let v = if strict { v.wrapping_add(U256::ONE) } else { v };
                    lo = Some(lo.map_or(v, |l| l.max(v)));
                }
            }
        }
        args[q] = match (lo, hi) {
            (None, None) => continue,
            (Some(lo), Some(hi)) if lo <= hi => match r.below(8) {
                0 | 1 => lo,
                2 | 3 => hi,
                4 => hi.wrapping_add(U256::ONE),
                _ => lo.wrapping_add(and(hi.wrapping_sub(lo), r.u256())),
            },
            (_, Some(hi)) => match r.below(8) {
                0 | 1 => hi,
                2 => half(hi),
                3 | 4 => and(hi, r.u256()),
                5 => and(hi, U256::from_u64(r.next() & 0xffff)),
                6 => U256::ZERO,
                _ => hi.wrapping_add(U256::ONE),
            },
            (Some(lo), None) => match r.below(8) {
                0 | 1 => lo,
                2..=5 => lo.wrapping_add(U256::from_u64(r.next() & 0xf)),
                6 => lo.wrapping_sub(U256::ONE),
                _ => U256::MAX,
            },
        };
    }
}

fn fail(seed: u64, i: u64, msg: String) -> String {
    format!("DST FAILURE seed={seed:#x} op#{i}: {msg}\nreplay: TL_SEED={seed:#x} cargo test --release --test dst")
}

/// The pool for a program: pool(), then any address constant it lacks (such
/// as fees.tl's FEE_MANAGER), so constant keys resolve. tip20 programs add
/// nothing, so their streams are unchanged.
fn pool_for(prog: &Program) -> Vec<U256> {
    let mut p = pool();
    for c in &prog.consts {
        if c.ty == Ty::Address && !p.contains(&c.value) {
            p.push(c.value);
        }
    }
    p
}

/// fees.tl: every holder starts with some balance of every token, and the
/// ghost token_supply is their total, so sum(balance) + sum(fm_balance) ==
/// token_supply holds from the start.
fn init_fees(prog: &Program, pair: &mut Pair, r: &mut Rng) {
    let (Some(balance), Some(supply)) = (prog.state("balance"), prog.state("token_supply")) else { return };
    if prog.state("fm_balance").is_none() {
        return;
    }
    let mut total = U256::ZERO;
    for t in 0..ADDRS {
        for h in 0..ADDRS {
            let v = if r.below(4) == 0 { U256::ZERO } else { U256::from_u64(r.next() >> 16) };
            put_at(pair, balance as u8, t, h, v);
            total = total.checked_add(v).expect("small balances");
        }
    }
    put_at(pair, supply as u8, 0, 0, total);
}

fn run_seed(prog: &Program, seed: u64, n_ops: u64) -> Result<Run, String> {
    let pool = pool_for(prog);
    let mut r = Rng(seed);
    let mut pair = Pair::new(prog, &pool);
    let mut stats = Stats::default();
    let mut trace = Trace::new(seed);
    let transfer_from = prog.op("transfer_from");
    let allowance = prog.state("allowance").map_or(0, |a| a as u8);
    init_roles(prog, &mut pair);
    init_token(prog, &mut pair, &mut r);
    init_fees(prog, &mut pair, &mut r);
    redraw_externs(prog, &mut pair, &mut r);

    for i in 0..n_ops {
        if r.below(64) == 0 {
            redraw_externs(prog, &mut pair, &mut r);
        }
        // Now and then the setup grants come back (an admin re-seating the
        // token's operators), so a run that renounced or re-administered its
        // roles early does not spend the rest of it unable to mint.
        if r.below(256) == 0 {
            init_roles(prog, &mut pair);
        }
        let op_index = draw_op(&mut r, prog);
        let op = &prog.ops[op_index];
        let mut args = Vec::with_capacity(op.params.len());
        for p in &op.params {
            let a = match p.ty {
                Ty::Address => address(&mut r, &pool),
                Ty::Bytes32 => role(&mut r, &pool),
                Ty::U64 => pool[r.below(U64S)],
                Ty::U256 => interesting(&mut r, prog, &pair.interp, &pool),
            };
            args.push(a);
        }
        steer(prog, &pair.interp.state, op, &pool, &mut args, &mut r);
        let pre_allowance = if transfer_from == Some(op_index) {
            pair.interp.state.get(&Key { state: allowance, k0: args[1], k1: args[0] })
        } else {
            U256::ZERO
        };

        let want = pair.step(op_index, &args).map_err(|m| fail(seed, i, m))?;
        if std::env::var("TL_DST_DEBUG").is_ok() {
            eprintln!("DBG {i} {} {:?} {:?}", op.name, args, want);
        }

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
fn rust_dst_interpreter_and_native_code_agree() {
    dst_program("tip20_core.tl", &base());
}

#[test]
fn rust_dst_tip20_interpreter_and_native_code_agree() {
    dst_program("tip20.tl", &parse(TIP20).expect("tip20.tl parses"));
}

fn dst_program(file: &str, prog: &Program) {
    assert!(prog.ops.len() <= 32);
    let one = env_u64("TL_SEED");
    let first = one.unwrap_or(0x5eed0001);
    let n_seeds = if one.is_some() { 1 } else { env_u64("TL_SEEDS").unwrap_or(32) };
    let n_ops = env_u64("TL_OPS").unwrap_or(40_000);
    eprintln!("dst: {file}: {n_seeds} seed(s) from {first:#x}, {n_ops} ops each");
    let mut total = Stats::default();
    for s in 0..n_seeds {
        let seed = first + s;
        // Straight to stderr, past the test harness's capture, so even a
        // crash in native code (a ud2 trap) names its seed.
        let _ = writeln!(std::io::stderr(), "dst: seed={seed:#x}");
        match run_seed(prog, seed, n_ops) {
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
        // TIP-20 supply ops must succeed often enough to exercise their writes.
        for name in ["mint", "burn", "burn_at"] {
            if prog.state("total_supply").is_none() {
                break;
            }
            if let Some(i) = prog.op(name) {
                let calls = total.per_op_ok[i] + total.per_op_revert[i];
                assert!(
                    total.per_op_ok[i] * 20 >= calls,
                    "{name}: {} ok of {calls} calls, under 5%",
                    total.per_op_ok[i]
                );
            }
        }
        assert!(total.alias_ok > 0);
        assert!(total.zero_amount_ok > 0);
        if prog.op("transfer_from").is_some() {
            assert!(total.infinite_allowance_ok > 0);
        }
    }
}

#[test]
fn rust_dst_fees_interpreter_and_native_code_agree() {
    dst_program("fees.tl", &parse(FEES).expect("fees.tl parses"));
}

#[test]
fn rust_dst_a_seed_replays_exactly() {
    let prog = parse(TIP20).expect("tip20.tl parses");
    let a = run_seed(&prog, 0xdecaf, 5_000).unwrap();
    let b = run_seed(&prog, 0xdecaf, 5_000).unwrap();
    assert_eq!(a.trace, b.trace);
    assert_eq!(a.store, b.store);
    let c = run_seed(&prog, 0xdecaf + 1, 5_000).unwrap();
    assert_ne!(a.trace, c.trace);
}

/// The tl0 DST (tl0 interpreter against gen.tl's code, every cell and
/// invariant after each op) draws the same operations as run_seed and sees
/// the same outcomes: its FNV-1a trace for each seed equals the Rust DST's.
#[test]
fn tl0_dst_matches_the_rust_dst() {
    for (file, text) in [("tip20_core.tl", BASE), ("tip20.tl", TIP20)] {
        let prog = parse(text).expect("parses");
        let first = env_u64("TL_SEED").unwrap_or(0x5eed0001);
        let n_seeds = env_u64("TL_TL0_SEEDS").unwrap_or(8);
        let n_ops = env_u64("TL_TL0_OPS").unwrap_or(20_000);
        let (code, out) = run(tl0_dst(), text, &seeds_args(first, n_seeds, n_ops));
        assert_eq!(code, Some(0), "tl0 dst on {file}: {out}");
        for s in 0..n_seeds {
            let seed = first + s;
            let want = run_seed(&prog, seed, n_ops).unwrap();
            let line = format!(
                "seed {seed:#x} ops {n_ops} ok {} reverts {} trace {:#x}",
                want.stats.ok, want.stats.reverts, want.trace
            );
            assert!(out.lines().any(|l| l == line), "{file} seed {seed:#x}: want '{line}' in\n{out}");
        }
        eprintln!("dst: tl0 DST matched the Rust DST on {file}, {} ops ({n_seeds} seeds)", n_seeds * n_ops);
    }
}

/// gen.tl's batched entries (g_batch_op) equal n single calls on every op of
/// examples/tip20_core.tl and examples/tip20.tl: the tl0 differential test
/// src-tl/tests/batch.tl, built with stage0.
#[test]
fn batched_entry_equals_single_calls() {
    let root = Path::new(ROOT);
    let dir = std::env::temp_dir().join(format!("tl-dst-tl0-{}-batch", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let files: Vec<PathBuf> = [
        "rt",
        "u256",
        "num",
        "lex",
        "parse",
        "interp",
        "x86",
        "gen",
        "dst/rng",
        "dst/store",
        "dst/native",
        "dst/modes",
        "dst/main",
        "tests/batch",
    ]
    .iter()
    .map(|f| root.join(format!("src-tl/{f}.tl")))
    .collect();
    let exe = dir.join("batch");
    let out = Command::new(env!("CARGO_BIN_EXE_tlc")).arg("build0").args(&files).arg("-o").arg(&exe).output().unwrap();
    assert!(out.status.success(), "tlc build0 batch: {}", String::from_utf8_lossy(&out.stderr));
    for program in [BASE, TIP20] {
        let (code, text) = run(&exe, program, &[]);
        assert_eq!(code, Some(0), "{text}");
        assert!(text.starts_with("batch: runs=") && text.trim_end().ends_with(" ok"), "{text}");
    }
}

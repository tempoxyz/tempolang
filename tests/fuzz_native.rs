//! Native-code soundness: random programs through the checker, and for every
//! operation it accepts, the x86-64 backend's code against the interpreter.
//!
//! Each seed generates a program (tests/common/gen.rs). The checker accepts
//! or rejects each operation; the accepted ones form a program that
//! x86::compile turns into machine code. Then, from many random and extreme
//! states that satisfy the invariants (max_u256 and max_u128 edges, values
//! equal to or one off other cells, sums at the edge, aliased keys), random
//! calls run through both the interpreter and the native code: outcomes
//! (ok, or the same revert) and every cell must agree after every call. A
//! difference is a miscompile; the test prints the program, the state and
//! the call. An interpreter fault on an accepted program is a checker
//! soundness bug: it is reported separately, and the native code is not run
//! on that call (it would trap).
//!
//! examples/tip20_core.tl and tests/cover.tl go through the same harness,
//! from random states rather than from genesis.
//!
//! TL_NATIVE_SEED, TL_NATIVE_PROGRAMS, TL_NATIVE_STATES and TL_NATIVE_CALLS
//! replay and scale it.
//!
//! Sensitivity, measured by mutating src/x86.rs by hand: this test kills 11
//! of 12 backend mutants (tests/native_cover.rs kills 7): no zeroing of let
//! slots (the bug the review of tempolang#1 found), an equality or a
//! less-than chain that skips the top limb, a borrow dropped into limb 1, no
//! carry into the top limb, a store that drops the top limb, temporaries
//! overlapping locals, a right operand's temporary overwriting the left's,
//! a then-branch falling into its else, <= compiled as <, and an address atom
//! compared on one limb. The survivor removes the overflow trap, which no
//! checked program reaches (the checker proves it), so it is equivalent here.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]
// Pool indices address both POOL and the native store.
#![allow(clippy::needless_range_loop)]

mod common;

use common::progs::gen_program;
use common::{Rng, env_u64};
use tempolang::ast::{InvKind, Program, StateKind, Ty};
use tempolang::check::check;
use tempolang::exec::{Native, PoolCells};
use tempolang::interp::{Interp, Key, Outcome, State, check_invariants};
use tempolang::num::U256;
use tempolang::parse::parse;

/// Address 0, small addresses and the largest one: every map key the calls use.
const POOL: [U256; 4] = [U256::ZERO, U256::ONE, U256([2, 0, 0, 0]), U256::MAX_ADDRESS];

fn extreme(r: &mut Rng) -> U256 {
    match r.below(14) {
        0 => U256::ZERO,
        1 => U256::ONE,
        2 => U256([2, 0, 0, 0]),
        3 => U256::MAX_U128,
        4 => U256([u64::MAX - 1, u64::MAX, 0, 0]),
        5 => U256([0, 0, 1, 0]),
        6 => U256::MAX,
        7 => U256([u64::MAX - 1, u64::MAX, u64::MAX, u64::MAX]),
        8 => U256([r.next() % 1000, 0, 0, 0]),
        9 => U256([r.next(), 0, 0, 0]),
        10 => U256([r.next(), r.next(), 0, 0]),
        11 => U256([r.next(), r.next(), r.next(), r.next()]),
        12 => U256([u64::MAX, 0, 0, 0]),
        // Limb boundaries: a carry or borrow across limbs 0/1, 1/2, 2/3.
        _ => U256([0, 1 << r.below(64), 0, 0]),
    }
}

/// Equal, one off, or off by one in a single higher limb only (equal low
/// limbs: a compare that skips a limb sees no difference).
fn near(r: &mut Rng, v: U256) -> U256 {
    let mut d = U256::ZERO;
    match r.below(8) {
        0 | 1 => d = U256::ONE,
        2 | 3 => d.0[1 + r.below(3)] = 1,
        _ => return v,
    }
    if r.chance(1, 2) { v.checked_add(d).unwrap_or(v) } else { v.checked_sub(d).unwrap_or(v) }
}

fn key(prog: &Program, v: usize, a: usize, b: usize) -> Key {
    let k0 = if prog.states[v].kind == StateKind::Scalar { U256::ZERO } else { POOL[a] };
    let k1 = if prog.states[v].kind == StateKind::Map2 { POOL[b] } else { U256::ZERO };
    Key { state: v as u8, k0, k1 }
}

fn shape(kind: StateKind) -> (usize, usize) {
    let n = POOL.len();
    match kind {
        StateKind::Scalar => (1, 1),
        StateKind::Map1 => (n, 1),
        StateKind::Map2 => (n, n),
    }
}

/// One random state over the pool that satisfies every invariant, the same
/// in the interpreter's and the native code's store; None after too many
/// tries (the caller falls back to genesis or to the evolved state).
fn random_state(r: &mut Rng, prog: &Program) -> Option<(State, PoolCells)> {
    for _ in 0..64 {
        let mut store = PoolCells::new(prog, &POOL);
        let small = r.chance(1, 2);
        let mut seen: Vec<U256> = Vec::new();
        for (v, st) in prog.states.iter().enumerate() {
            let (na, nb) = shape(st.kind);
            let sparse = if st.kind == StateKind::Scalar { 0 } else { 2 + r.below(3) };
            for a in 0..na {
                for b in 0..nb {
                    let x = if r.below(5) < sparse {
                        U256::ZERO
                    } else if !seen.is_empty() && r.chance(1, 4) {
                        let s = seen[r.below(seen.len())];
                        near(r, s)
                    } else if small {
                        U256([r.next() % 64, 0, 0, 0])
                    } else {
                        extreme(r)
                    };
                    seen.push(x);
                    store.set(v as u8, a, b, x);
                }
            }
        }
        // Conservation fixes a scalar to its map's sum.
        let mut fits = true;
        for inv in &prog.invariants {
            if let InvKind::Conserve { map, scalar } = inv.kind {
                let (na, nb) = shape(prog.states[map as usize].kind);
                let mut sum = Some(U256::ZERO);
                for a in 0..na {
                    for b in 0..nb {
                        sum = sum.and_then(|s| s.checked_add(store.get(map, a, b)));
                    }
                }
                match sum {
                    Some(s) => store.set(scalar, 0, 0, s),
                    None => fits = false,
                }
            }
        }
        if !fits || check_invariants(prog, &store).is_some() {
            continue;
        }
        let mut state = State::default();
        for (v, st) in prog.states.iter().enumerate() {
            let (na, nb) = shape(st.kind);
            for a in 0..na {
                for b in 0..nb {
                    state.put(key(prog, v, a, b), store.get(v as u8, a, b));
                }
            }
        }
        return Some((state, store));
    }
    None
}

fn args_for(r: &mut Rng, prog: &Program, op: usize, store: &PoolCells) -> Vec<U256> {
    let cell = |r: &mut Rng| {
        let v = r.below(prog.states.len());
        let (na, nb) = shape(prog.states[v].kind);
        store.get(v as u8, r.below(na), r.below(nb))
    };
    prog.ops[op]
        .params
        .iter()
        .map(|p| {
            if p.ty == Ty::Address {
                return POOL[r.below(POOL.len())];
            }
            match r.below(10) {
                0..=2 => {
                    let v = cell(r);
                    near(r, v)
                }
                3 => {
                    let v = cell(r);
                    near(r, U256::MAX.wrapping_sub(v))
                }
                4 => {
                    // The room between two cells (cap - supply).
                    let (a, b) = (cell(r), cell(r));
                    let d = if a >= b { a.wrapping_sub(b) } else { b.wrapping_sub(a) };
                    near(r, d)
                }
                _ => extreme(r),
            }
        })
        .collect()
}

fn dump(store: &PoolCells, prog: &Program) -> String {
    let mut out = Vec::new();
    for (v, st) in prog.states.iter().enumerate() {
        let (na, nb) = shape(st.kind);
        for a in 0..na {
            for b in 0..nb {
                let x = store.get(v as u8, a, b);
                if !x.is_zero() {
                    out.push(match st.kind {
                        StateKind::Scalar => format!("{}={x}", st.name),
                        StateKind::Map1 => format!("{}[{}]={x}", st.name, POOL[a]),
                        StateKind::Map2 => format!("{}[{}][{}]={x}", st.name, POOL[a], POOL[b]),
                    });
                }
            }
        }
    }
    out.join(" ")
}

#[derive(Default, Debug)]
struct Tally {
    programs: usize,
    ops: usize,
    /// Accepted ops with more than 16 cells (disp32 cell pointers).
    wide_ops: usize,
    max_slots: usize,
    states: usize,
    calls: usize,
    oks: usize,
    reverts: usize,
    /// Native code differing from the interpreter (outcome or a cell).
    miscompiles: Vec<String>,
    /// Interpreter faults on accepted operations: checker bugs.
    checker_faults: Vec<String>,
    /// x86::compile refusing a checked program.
    compile_errors: Vec<String>,
}

/// Fuzz one checked program: random invariant-satisfying states, then calls
/// that evolve the state on both sides. Stops at the first miscompile.
fn fuzz_program(r: &mut Rng, prog: &Program, src: &str, states: usize, calls: usize, t: &mut Tally) {
    let native = match Native::new(prog) {
        Ok(n) => n,
        Err(e) => {
            t.compile_errors.push(format!("{e}\n{src}"));
            return;
        }
    };
    t.programs += 1;
    t.ops += prog.ops.len();
    for op in &prog.ops {
        let n = tempolang::x86::collect_slots(prog, op).len();
        t.max_slots = t.max_slots.max(n);
        t.wide_ops += (n > 16) as usize;
    }
    let mut interp = Interp::new(prog);
    for si in 0..states {
        let (state, mut store) = match random_state(r, prog) {
            Some(s) => s,
            None if si == 0 => (State::default(), PoolCells::new(prog, &POOL)),
            None => continue,
        };
        t.states += 1;
        interp.state = state;
        for _ in 0..calls {
            let op = r.below(prog.ops.len());
            let args = args_for(r, prog, op, &store);
            let before_i = interp.state.clone();
            let before = dump(&store, prog);
            let want = interp.call(op, &args);
            t.calls += 1;
            let name = &prog.ops[op].name;
            let call = format!("op {name}({})", args.iter().map(|a| a.to_string()).collect::<Vec<_>>().join(", "));
            if let Outcome::Fault(f) = want {
                t.checker_faults.push(format!("{call}: interpreter fault {f}\n  state: {before}\n{src}"));
                interp.state = before_i;
                return;
            }
            let got = native.run(op, &args, &mut store);
            let got_name = native.error_name(got);
            let bad = match want {
                Outcome::Ok if got != 0 => Some(format!("interpreter ok, native returned {got} ({got_name:?})")),
                Outcome::Revert(e) if got_name != Some(e) => {
                    Some(format!("interpreter reverted {e}, native returned {got} ({got_name:?})"))
                }
                _ => None,
            };
            match want {
                Outcome::Ok => t.oks += 1,
                _ => t.reverts += 1,
            }
            let bad = bad.or_else(|| {
                for (v, st) in prog.states.iter().enumerate() {
                    let (na, nb) = shape(st.kind);
                    for a in 0..na {
                        for b in 0..nb {
                            let x = interp.state.get(&key(prog, v, a, b));
                            let y = store.get(v as u8, a, b);
                            if x != y {
                                return Some(format!(
                                    "{}[{}][{}] is {x} in the interpreter, {y} in native code",
                                    st.name, POOL[a], POOL[b]
                                ));
                            }
                        }
                    }
                }
                None
            });
            if let Some(why) = bad {
                t.miscompiles.push(format!("MISCOMPILE {call}: {why}\n  state: {before}\n{src}"));
                return;
            }
        }
    }
}

/// The program made of the operations the checker accepted, or None.
fn accepted_part(prog: &Program) -> Option<Program> {
    let res = check(prog);
    let mut p = prog.clone();
    p.ops.retain(|op| !res.diags.iter().any(|d| d.op == op.name));
    if p.ops.is_empty() || res.diags.iter().any(|d| d.op.is_empty()) {
        return None;
    }
    let again = check(&p);
    assert!(again.ok(), "dropping rejected ops changed the verdict on the rest: {:?}", again.diags);
    Some(p)
}

fn report(t: &Tally) {
    for m in t.miscompiles.iter().chain(&t.checker_faults).chain(&t.compile_errors).take(5) {
        eprintln!("{m}");
    }
    assert!(t.compile_errors.is_empty(), "{} checked programs failed to compile", t.compile_errors.len());
    assert!(t.miscompiles.is_empty(), "{} miscompiles", t.miscompiles.len());
    assert!(t.checker_faults.is_empty(), "{} checker faults", t.checker_faults.len());
}

#[test]
fn native_code_matches_the_interpreter_on_random_checked_programs() {
    let seed = env_u64("TL_NATIVE_SEED").unwrap_or(0x0a71_7e5e);
    // Debug builds run the interpreter about 20x slower: a smaller default.
    let programs = env_u64("TL_NATIVE_PROGRAMS").unwrap_or(if cfg!(debug_assertions) { 400 } else { 4000 }) as usize;
    let states = env_u64("TL_NATIVE_STATES").unwrap_or(24) as usize;
    let calls = env_u64("TL_NATIVE_CALLS").unwrap_or(12) as usize;
    let mut r = Rng(seed);
    let mut t = Tally::default();
    let (mut generated, mut rejected) = (0usize, 0usize);
    for _ in 0..programs {
        let src = gen_program(&mut r);
        let prog = parse(&src).unwrap_or_else(|d| panic!("generator made an unparsable program ({d}):\n{src}"));
        generated += 1;
        match accepted_part(&prog) {
            Some(p) => fuzz_program(&mut r, &p, &src, states, calls, &mut t),
            None => rejected += 1,
        }
    }
    eprintln!(
        "fuzz_native: seed {seed:#x}: {generated} programs, {rejected} with no accepted op; {} programs ({} ops, {} with more \
         than 16 cells, at most {}) compiled and fuzzed from {} states with {} calls ({} ok, {} reverts); {} miscompiles, {} checker faults, \
         {} compile errors",
        t.programs,
        t.ops,
        t.wide_ops,
        t.max_slots,
        t.states,
        t.calls,
        t.oks,
        t.reverts,
        t.miscompiles.len(),
        t.checker_faults.len(),
        t.compile_errors.len()
    );
    report(&t);
    assert!(t.programs * 4 > programs, "too few programs accepted to mean much: {}", t.programs);
    assert!(t.wide_ops > 0, "no accepted op reached more than 16 cells");
}

#[test]
fn hand_written_programs_from_random_states() {
    let mut t = Tally::default();
    for (name, src) in [("tip20_core", include_str!("../examples/tip20_core.tl")), ("cover", include_str!("cover.tl"))]
    {
        let prog = parse(src).unwrap();
        assert!(check(&prog).ok(), "{name} checks");
        let mut r = Rng(0x7172_0000 + src.len() as u64);
        fuzz_program(&mut r, &prog, name, 3000, 16, &mut t);
    }
    eprintln!("fuzz_native hand-written: {t:?}", t = (t.programs, t.states, t.calls, t.oks, t.reverts));
    report(&t);
}

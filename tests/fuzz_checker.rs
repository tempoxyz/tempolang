//! Random tl-ledger programs against the checker, with the interpreter as
//! the oracle.
//!
//! Each seed generates a program: three maps and scalars, a random subset of
//! invariants (conservation included), and operations built from TIP-20-like
//! templates (mutated) or from scratch: requires, lets, ifs, and =, +=, -= on
//! scalars, one- and two-key maps, with address parameters that alias.
//!
//! The checker accepts or rejects each operation. For every ACCEPTED one, the
//! interpreter runs it from many random and extreme states that satisfy the
//! invariants (max_u256 and max_u128 edges, values equal to or one off other
//! cells, aliased keys) and every call must end without an arithmetic fault
//! and with every invariant holding. Any violation is a wrong "ok": the test
//! fails and prints the program, state and arguments.
//!
//! For every operation rejected for a semantic reason (overflow, underflow,
//! invariant, conservation), the same search looks for a concrete violation;
//! rejections without one found are reported as over-rejection (an upper
//! bound: the search is random, not exhaustive).
//!
//! TL_FUZZ_SEED and TL_FUZZ_PROGRAMS replay and scale it.

use tempolang::check::check;
use tempolang::diag::Kind;
use tempolang::interp::{Interp, Key, Outcome, State, check_invariants};
use tempolang::num::U256;
use tempolang::parse::parse;

#[path = "common/fuzzgen.rs"]
mod fuzzgen;
use fuzzgen::{Rng, gen_program};

fn env_u64(name: &str) -> Option<u64> {
    let v = std::env::var(name).ok()?;
    let v = v.trim();
    match v.strip_prefix("0x") {
        Some(h) => u64::from_str_radix(h, 16).ok(),
        None => v.parse().ok(),
    }
}

// --- states and arguments ------------------------------------------------------

const POOL: [U256; 4] = [U256::ZERO, U256::ONE, U256([2, 0, 0, 0]), U256::MAX_ADDRESS];

fn value(r: &mut Rng) -> U256 {
    match r.below(13) {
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
        _ => U256([u64::MAX, u64::MAX, u64::MAX, u64::MAX >> 1]),
    }
}

fn near(r: &mut Rng, v: U256) -> U256 {
    match r.below(4) {
        0 => v.checked_add(U256::ONE).unwrap_or(v),
        1 => v.checked_sub(U256::ONE).unwrap_or(v),
        _ => v,
    }
}

fn scalar_key(s: usize) -> Key {
    Key::scalar(3 + s as u8)
}

/// One random state; the caller keeps it only if the invariants hold.
fn random_state(r: &mut Rng, conserve_m: bool, conserve_m1: bool, conserve_a: bool) -> State {
    let mut st = State::default();
    // Small states satisfy tight invariant sets (s0 <= 1000, chains of <=)
    // often; the rest hit the u256 and u128 edges.
    let small = r.chance(1, 2);
    let mut sum_m = Some(U256::ZERO);
    for k0 in POOL {
        let v = if r.chance(2, 5) {
            U256::ZERO
        } else if small {
            U256([r.next() % 50, 0, 0, 0])
        } else {
            value(r)
        };
        sum_m = sum_m.and_then(|s| s.checked_add(v));
        st.put(Key { state: 0, k0, k1: U256::ZERO }, v);
    }
    let mut sum_a = Some(U256::ZERO);
    for k0 in POOL {
        for k1 in POOL {
            let v = if r.chance(3, 5) {
                U256::ZERO
            } else if small {
                U256([r.next() % 50, 0, 0, 0])
            } else {
                value(r)
            };
            sum_a = sum_a.and_then(|s| s.checked_add(v));
            st.put(Key { state: 1, k0, k1 }, v);
        }
    }
    // An extra balance off the pool, so sums cover entries no op touches.
    if r.chance(1, 3) {
        let v = if small { U256([r.next() % 50, 0, 0, 0]) } else { value(r) };
        sum_m = sum_m.and_then(|s| s.checked_add(v));
        st.put(Key { state: 0, k0: U256([77, 0, 0, 0]), k1: U256::ZERO }, v);
    }
    let mut s = [U256::ZERO; 3];
    for i in 0..3 {
        s[i] = if small { U256([r.next() % 400, 0, 0, 0]) } else { value(r) };
        if i > 0 && r.chance(1, 2) {
            let j = r.below(i);
            s[i] = near(r, s[j]);
        }
    }
    if conserve_m {
        s[0] = sum_m.unwrap_or(U256::MAX);
    }
    if conserve_a {
        s[2] = sum_a.unwrap_or(U256::MAX);
    }
    if conserve_m1 {
        s[1] = sum_m.unwrap_or(U256::MAX);
    }
    if r.chance(1, 2) {
        // Relate the free scalars to the derived ones: equal or one off.
        for i in [1usize, 2, 0] {
            if (i == 0 && conserve_m) || (i == 1 && conserve_m1) || (i == 2 && conserve_a) {
                continue;
            }
            if r.chance(1, 2) {
                let j = r.below(3);
                s[i] = near(r, s[j]);
            }
        }
    }
    for (i, v) in s.iter().enumerate() {
        st.put(scalar_key(i), *v);
    }
    st
}

fn args_for(r: &mut Rng, prog: &tempolang::ast::Program, op: usize, st: &State) -> Vec<U256> {
    let mut out = Vec::new();
    for p in &prog.ops[op].params {
        if p.ty == tempolang::ast::Ty::Address {
            out.push(POOL[r.below(POOL.len())]);
        } else if r.chance(2, 5) {
            // A value next to a live cell, to hit require boundaries.
            let k0 = POOL[r.below(4)];
            let k = match r.below(3) {
                0 => scalar_key(r.below(3)),
                1 => Key { state: 0, k0, k1: U256::ZERO },
                _ => Key { state: 1, k0, k1: POOL[r.below(4)] },
            };
            let v = st.get(&k);
            let v = if r.chance(1, 3) { U256::MAX.wrapping_sub(v) } else { v };
            out.push(near(r, v));
        } else {
            out.push(value(r));
        }
    }
    out
}

struct Violation {
    state: String,
    args: Vec<U256>,
    what: String,
}

fn dump(st: &State) -> String {
    let mut cells: Vec<String> =
        st.cells.iter().map(|(k, v)| format!("({},{},{})={}", k.state, k.k0, k.k1, v)).collect();
    cells.sort();
    cells.join(" ")
}

/// Run op from many invariant-satisfying states; the first fault or broken
/// invariant is returned.
fn search(
    r: &mut Rng,
    prog: &tempolang::ast::Program,
    op: usize,
    budget: usize,
    calls: &mut usize,
) -> Option<Violation> {
    let conserve_m = prog.invariants.iter().any(|i| i.text == "sum(m) == s0");
    let conserve_m1 = prog.invariants.iter().any(|i| i.text == "sum(m) == s1");
    let conserve_a = prog.invariants.iter().any(|i| i.text == "sum(a) == s2");
    let mut interp = Interp::new(prog);
    let mut found_states = 0;
    for _ in 0..budget * 25 {
        if found_states >= budget {
            break;
        }
        let st = random_state(r, conserve_m, conserve_m1, conserve_a);
        if check_invariants(prog, &st).is_some() {
            continue;
        }
        found_states += 1;
        interp.state = st;
        for _ in 0..6 {
            let before = interp.state.clone();
            let args = args_for(r, prog, op, &before);
            let out = interp.call(op, &args);
            *calls += 1;
            let what = match out {
                Outcome::Fault(f) => Some(format!("fault: {f}")),
                _ => check_invariants(prog, &interp.state).map(|inv| format!("invariant {inv} broken")),
            };
            if let Some(what) = what {
                return Some(Violation { state: dump(&before), args, what });
            }
        }
    }
    None
}

#[test]
fn checker_accepts_only_what_the_interpreter_confirms() {
    let seed = env_u64("TL_FUZZ_SEED").unwrap_or(0x5eed_c4ec);
    let programs = env_u64("TL_FUZZ_PROGRAMS").unwrap_or(3000) as usize;
    let mut r = Rng(seed);
    let (mut accepted_ops, mut accepted_programs, mut calls) = (0usize, 0usize, 0usize);
    let (mut semantic_rejects, mut justified, mut other_rejects, mut parse_fail) = (0usize, 0usize, 0usize, 0usize);
    let mut wrong: Vec<String> = Vec::new();
    let tip20 = include_str!("../examples/tip20_core.tl");
    for n in 0..programs {
        let src = if n == 0 { tip20.to_string() } else { gen_program(&mut r) };
        let prog = match parse(&src) {
            Ok(p) => p,
            Err(d) => {
                parse_fail += 1;
                if parse_fail <= 3 {
                    eprintln!("generator made an unparsable program ({d}):\n{src}");
                }
                continue;
            }
        };
        let res = check(&prog);
        assert!(!res.diags.iter().any(|d| d.kind == Kind::Genesis), "generator invariants hold at genesis");
        if res.diags.is_empty() {
            accepted_programs += 1;
        }
        // tip20_core's balances are keyed differently; the state generator
        // knows the fuzz layout, so tip20 only counts as accepted.
        if n == 0 {
            continue;
        }
        for (oi, op) in prog.ops.iter().enumerate() {
            let diag = res.diags.iter().find(|d| d.op == op.name);
            match diag {
                None => {
                    accepted_ops += 1;
                    if let Some(v) = search(&mut r, &prog, oi, 40, &mut calls) {
                        wrong.push(format!(
                            "WRONG OK: op {} {}\n  state: {}\n  args: {:?}\n{}",
                            op.name,
                            v.what,
                            v.state,
                            v.args.iter().map(|a| a.to_string()).collect::<Vec<_>>(),
                            src
                        ));
                    }
                }
                Some(d)
                    if matches!(d.kind, Kind::Overflow | Kind::Underflow | Kind::Invariant | Kind::Conservation) =>
                {
                    semantic_rejects += 1;
                    if search(&mut r, &prog, oi, 40, &mut calls).is_some() {
                        justified += 1;
                    } else if std::env::var("TL_FUZZ_SHOW").is_ok() {
                        eprintln!(
                            "UNEXPLAINED {}: {}
{}",
                            op.name, d, src
                        );
                    }
                }
                Some(_) => other_rejects += 1,
            }
        }
    }
    let over = semantic_rejects - justified;
    eprintln!(
        "fuzz_checker: seed {seed:#x}, {programs} programs ({parse_fail} unparsable), {accepted_programs} accepted whole, \
         {accepted_ops} accepted ops fuzzed with {calls} interpreter calls, {} wrong oks; \
         {semantic_rejects} semantic rejections, {justified} with a counterexample found, {over} without \
         ({:.1}% over-rejection upper bound); {other_rejects} other rejections (require after write, limits)",
        wrong.len(),
        100.0 * over as f64 / semantic_rejects.max(1) as f64
    );
    for w in wrong.iter().take(5) {
        eprintln!("{w}");
    }
    assert_eq!(parse_fail, 0, "the generator must only make well-formed programs");
    assert!(wrong.is_empty(), "{} wrong oks", wrong.len());
}

/// Regression: a later atom of a conjunction runs only when the earlier ones
/// held, so its overflow obligation may assume them (as the interpreter and
/// native code short-circuit). Before the fix this was rejected as a
/// possible overflow of s + x although x <= m[p] <= s <= max_u128.
#[test]
fn conjunction_atoms_assume_the_atoms_before_them() {
    let src = "ledger t; state m: map[address] u256; state s: u256; state c: u256;
        invariant cap: c <= max_u128; invariant b: s <= c; invariant k: sum(m) == s;
        op f(p: address, x: u256) { require x <= m[p] && s + x > x else E; m[p] -= x; s -= x; }";
    let res = check(&parse(src).unwrap());
    assert!(res.ok(), "{:?}", res.diags);
    // The assumption is scoped: without the first atom it is rejected, and
    // the facts from a failed branch do not leak into the else branch.
    let bad = src.replace("x <= m[p] && s + x > x", "s + x > x && x <= m[p]");
    let res = check(&parse(&bad).unwrap());
    assert_eq!(res.diags.len(), 1);
    assert_eq!(res.diags[0].kind, Kind::Overflow);
    let leak = "ledger t; state m: map[address] u256; state s: u256; invariant k: sum(m) == s;
        op f(p: address, x: u256, y: u256) { if x <= m[p] && y > 0 { m[p] -= x; s -= x; } else { m[p] -= x; s -= x; } }";
    let res = check(&parse(leak).unwrap());
    assert_eq!(res.diags.len(), 1, "{:?}", res.diags);
    assert_eq!(res.diags[0].kind, Kind::Underflow);
    assert!(res.diags[0].path.contains("else"));
    // Atoms after a statically false address atom never run.
    let dead = "ledger t; state s: u256;
        op f(p: address, q: address, x: u256) { require p != q && s + x > 0 else E; s = x; }";
    let res = check(&parse(dead).unwrap());
    assert_eq!(res.diags.len(), 1, "only p != q evaluates s + x: {:?}", res.diags);
    assert!(res.diags[0].aliasing.contains("p != q"));
}

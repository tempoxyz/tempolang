//! A differential test of the x86-64 backend on tests/cover.tl, a program
//! that exercises every construct the backend emits (tip20_core.tl uses only
//! <=, >= and !=): random operations through the interpreter and the native
//! code, comparing outcomes, every cell and every invariant after each.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

mod common;

use common::{Pair, Rng, env_u64};
use tempolang::ast::Ty;
use tempolang::interp::Outcome;
use tempolang::num::U256;
use tempolang::parse::parse;

const COVER: &str = include_str!("cover.tl");

fn value(r: &mut Rng, pair: &Pair) -> U256 {
    let lo = pair.store.get(4, 0, 0);
    let hi = pair.store.get(3, 0, 0);
    match r.below(14) {
        0 => U256::ZERO,
        1 => U256::from_u64(r.below(8) as u64),
        2 => U256::from_u64(r.below(120) as u64),
        3 => U256::from_u64(r.below(6000) as u64),
        4 => U256::from_u64(995 + r.below(10) as u64),
        5 => U256::from_u64(4995 + r.below(10) as u64),
        6 => lo,
        7 => hi,
        8 => lo.wrapping_add(U256::from_u64(r.below(3) as u64)),
        9 => U256::MAX_U128,
        10 => U256::MAX,
        11 => r.u256(),
        12 => r.u128(),
        _ => U256::from_u64(1_000_000 + r.below(5) as u64 - 2),
    }
}

#[test]
fn native_code_matches_the_interpreter_on_every_construct() {
    let prog = parse(COVER).expect("cover.tl parses");
    let pool = [U256::from_u64(7), U256::from_u64(8), U256::from_u64(9), U256::MAX_ADDRESS];
    let seeds = env_u64("TL_SEEDS").unwrap_or(8);
    let n_ops = env_u64("TL_OPS").unwrap_or(40_000);
    let mut ok = vec![0u64; prog.ops.len()];
    let mut reverts = std::collections::BTreeSet::new();
    for seed in 0..seeds {
        let mut r = Rng(0xc0de_0000 + seed);
        let mut pair = Pair::new(&prog, &pool);
        for i in 0..n_ops {
            let op = r.below(prog.ops.len());
            let args: Vec<U256> = prog.ops[op]
                .params
                .iter()
                .map(|p| if p.ty == Ty::Address { pool[r.below(pool.len())] } else { value(&mut r, &pair) })
                .collect();
            match pair.step(op, &args) {
                Ok(Outcome::Ok) => ok[op] += 1,
                Ok(Outcome::Revert(e)) => {
                    reverts.insert((prog.ops[op].name.clone(), e.to_string()));
                }
                Ok(Outcome::Fault(_)) => unreachable!(),
                Err(m) => panic!("cover seed {seed} op#{i}: {m}"),
            }
        }
    }
    for (i, op) in prog.ops.iter().enumerate() {
        eprintln!("cover: {}: {} ok", op.name, ok[i]);
        assert!(ok[i] > 0, "{} never succeeded", op.name);
    }
    eprintln!("cover: reverts seen: {reverts:?}");
    // Every require fired somewhere, except two that cannot: set_range Never
    // and bump Full (count would need max_u128 increments).
    assert_eq!(reverts.len(), 13, "{reverts:?}");
}

/// A let declared in a skipped branch reads 0 in native code too, even when
/// an earlier call left its stack slot dirty (review of tempolang#1).
#[test]
fn a_let_in_a_skipped_branch_reads_zero() {
    let src = "ledger stale;\nstate bal: map[address] u256;\nstate total: u256;\ninvariant cap: total <= max_u128;\ninvariant conserve: sum(bal) == total;\n\
op scribble(x: u256) {\n    let a = x;\n    let b = a;\n    require b <= max_u256 else Never;\n}\n\
op f(to: address, x: u256) {\n    require x <= max_u128 - total else Big;\n    if x > 0 {\n        let y = x;\n    }\n    bal[to] += y;\n    total += y;\n}\n";
    let prog = parse(src).expect("parses");
    let checked = tempolang::check::check(&prog);
    assert!(checked.ok(), "{:?}", checked.diags);
    let pool = [U256::from_u64(7)];
    let mut pair = Pair::new(&prog, &pool);
    for _ in 0..64 {
        pair.step(0, &[U256::from_u64(0xdead_beef)]).expect("scribble agrees");
        pair.step(1, &[pool[0], U256::ZERO]).expect("f agrees on the skipped path");
    }
}

#[test]
fn non_ascii_source_is_a_syntax_error_not_a_panic() {
    for src in ["ledger x;\nop f() { é }", "ledger x;\n€", "ledger x;\nstate s: u256;\nop f() { s +€ }"] {
        assert!(parse(src).is_err());
    }
}

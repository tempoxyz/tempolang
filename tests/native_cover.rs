//! Regression tests of the Rust x86-64 backend (src/x86.rs) until it is
//! deleted. The random differential test on tests/cover.tl runs in tl0:
//! tests/dst.rs's native_cover_in_tl0 (src-tl/dst, mode 4) against the code
//! src-tl/gen.tl compiles.
#![cfg(all(target_arch = "x86_64", target_os = "linux"))]

mod common;

use common::Pair;
use tempolang::num::U256;
use tempolang::parse::parse;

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

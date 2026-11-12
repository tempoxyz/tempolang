//! More mutation canaries on examples/tip20_core.tl. Each mutation is a bug
//! a person could plausibly write; the checker must reject the mutated
//! operation with the expected error kind (and invariant and alias case when
//! they matter). A second list holds mutations the checker is expected to
//! ACCEPT because they break no declared invariant: they document its blind
//! spots (allowance semantics are not invariants in v0), so a change that
//! starts rejecting them is noticed too.

use tempolang::check::check;
use tempolang::parse::parse;

const BASE: &str = include_str!("../examples/tip20_core.tl");

#[path = "common/canaries.rs"]
mod canaries;
use canaries::{BLIND_SPOTS, MORE_CANARIES as CANARIES};

#[test]
fn more_tip20_mutations_are_rejected_with_the_right_error() {
    let mut caught = 0;
    for &(name, find, replace, kind, op, inv, aliasing) in CANARIES {
        assert_eq!(BASE.matches(find).count(), 1, "canary '{name}' must match once");
        let src = BASE.replace(find, replace);
        let prog = parse(&src).unwrap_or_else(|d| panic!("canary '{name}' does not parse: {d}"));
        let res = check(&prog);
        let hit = res
            .diags
            .iter()
            .find(|d| d.op == op)
            .unwrap_or_else(|| panic!("canary '{name}': op {op} accepted; diags: {:?}", res.diags));
        assert!(
            hit.kind == kind && hit.invariant == inv && hit.aliasing.contains(aliasing),
            "canary '{name}': expected error[{}] (invariant '{inv}', aliasing '{aliasing}'), got {hit}",
            kind.name()
        );
        caught += 1;
    }
    eprintln!("more canaries: {caught}/{} rejected with the expected error", CANARIES.len());
}

#[test]
fn documented_blind_spots_are_accepted() {
    for &(name, find, replace) in BLIND_SPOTS {
        assert_eq!(BASE.matches(find).count(), 1, "blind spot '{name}' must match once");
        let res = check(&parse(&BASE.replace(find, replace)).unwrap());
        assert!(res.ok(), "blind spot '{name}' is now rejected (update the list): {:?}", res.diags);
    }
}

//! More mutation canaries on examples/tip20_core.tl. Each mutation is a bug
//! a person could plausibly write; the checker must reject the mutated
//! operation with the expected error kind (and invariant and alias case when
//! they matter). A second list holds mutations the checker is expected to
//! ACCEPT because they break no declared invariant: they document its blind
//! spots (allowance semantics are not invariants in v0), so a change that
//! starts rejecting them is noticed too. The runner is tempolang
//! (src-tl/tests/canaries.tl over src-tl/tests/lib/canary_table.tl); these tests
//! build it, run it and require its summary lines.

#[path = "common/canary_runner.rs"]
mod runner;
use runner::expect_line;

#[test]
fn more_tip20_mutations_are_rejected_with_the_right_error() {
    expect_line("canaries-more", "more canaries: 16/16 rejected with the expected error");
}

#[test]
fn documented_blind_spots_are_accepted() {
    expect_line("canaries-more", "blind spots: 3/3 accepted");
}

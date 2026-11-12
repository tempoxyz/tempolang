//! The differential oracle as a test: a short run on both forks. The only
//! divergence allowed is the known mint-overflow revert reason
//! (KNOWN_MINT_OVERFLOW); any outcome, state or invariant divergence, or a
//! new reason class, fails. The CLI (src/main.rs) runs the long version.

use tempo_chainspec::hardfork::TempoHardfork;
use tl_oracle::*;

#[test]
fn tl_matches_reference_tip20() {
    let prog = load_program();
    let mut report = Report::default();
    for fork in [TempoHardfork::T7, TempoHardfork::T15] {
        for seed in 0..4 {
            run_seed(&prog, fork, 0x7e57_0000 + seed, 1500, 4, &mut report);
        }
    }
    assert_eq!(report.ops, 2 * 4 * 1500);
    assert!(report.ok > 1000 && report.reverted > 1000, "both outcomes exercised: {report:?}");
    let unknown: Vec<_> = report.divergences.iter().take(5).collect();
    assert!(unknown.is_empty(), "divergences from the reference: {unknown:#?}");
    assert_eq!(report.matched as usize + report.divergences.len(), report.ops as usize);
}

/// With out-of-model recipients in the pool (zero, pathUSD), tip20_core.tl
/// refuses them as the reference does (its invalid_recipient extern, from
/// lane tip20-3): no divergence, and InvalidRecipient happens.
#[test]
fn probe_recipient_validation_matches() {
    let prog = load_program();
    let mut report = Report::default();
    run_seed_with(&prog, TempoHardfork::T15, 0x7e57_1000, 1500, &probe_pool(4), &mut report);
    let unknown: Vec<_> = report.divergences.iter().take(5).collect();
    assert!(unknown.is_empty(), "probe divergences: {unknown:#?}");
    assert!(report.reverted > 0);
}

/// The oracle is not vacuous: a mutant that the checker accepts (it keeps
/// every invariant) but that drops the infinite-allowance rule is caught as a
/// state divergence on transfer_from.
#[test]
fn oracle_catches_checker_accepted_mutant() {
    let src = TIP20_CORE.replace(
        "    if allowance[from][spender] != max_u256 {\n        allowance[from][spender] -= amount;\n    }\n",
        "    allowance[from][spender] -= amount;\n",
    );
    assert_ne!(src, TIP20_CORE, "mutation applied");
    let prog = load_program_from(&src);
    let mut report = Report::default();
    run_seed(&prog, TempoHardfork::T15, 0x7e57_2000, 3000, 4, &mut report);
    assert!(
        report.divergences.iter().any(|d| d.kind == Kind::State && d.op.name() == "transfer_from"),
        "mutant caught"
    );
}

/// The full surface: examples/tip20.tl (19 ops) through tl's interpreter,
/// tl's native x86-64 code and the reference with a live TIP-403 registry.
/// Native and interpreter must agree on everything; the interpreter and the
/// reference may differ only in the known class (full::known).
#[test]
fn tip20_full_interp_native_reference_agree() {
    let prog = full::load_full();
    let mut report = full::Report::new(&prog);
    for fork in [TempoHardfork::T7, TempoHardfork::T15] {
        for seed in 0..2 {
            full::run_seed(&prog, fork, 0x7e57_3000 + seed, 1500, 4, &mut report);
        }
    }
    let unknown: Vec<_> = report.divergences.iter().filter(|d| full::known(d).is_none()).take(5).collect();
    assert!(unknown.is_empty(), "divergences: {unknown:#?}");
    for (i, op) in prog.ops.iter().enumerate() {
        if !full::generated(&op.name) {
            continue;
        }
        assert!(report.per_op_ok[i] > 0, "{} never succeeded", op.name);
        if op.name != "approve" {
            assert!(report.per_op_revert[i] > 0, "{} never reverted", op.name);
        }
    }
    // The externs follow the registry: policy verdicts and protected owners refuse ops.
    for want in [("transfer", "PolicyForbids"), ("mint", "PolicyForbids"), ("burn_blocked", "PolicyForbids")] {
        assert!(report.reasons.iter().any(|(o, r)| o == want.0 && r == want.1), "{want:?} never seen");
    }
    assert!(report.env_steps > 0);
}

/// A mutant the checker accepts (burn_blocked without its policy check) is
/// caught on burn_blocked by the full oracle.
#[test]
fn full_oracle_catches_checker_accepted_mutant() {
    let line = "    require !may_send[from] else PolicyForbids;\n";
    let base = full::with_token(full::TIP20_FULL);
    let src = base.replacen(line, "", 1);
    assert_ne!(src, base, "mutation applied");
    let prog = load_program_from(&src);
    let mut report = full::Report::new(&prog);
    full::run_seed(&prog, TempoHardfork::T15, 0x7e57_4000, 3000, 4, &mut report);
    assert!(
        report.divergences.iter().any(|d| d.pair == full::Pair::InterpRef && d.op.starts_with("burn_blocked(")),
        "mutant caught"
    );
    assert!(report.divergences.iter().all(|d| d.pair == full::Pair::InterpRef), "native still agrees with interp");
}

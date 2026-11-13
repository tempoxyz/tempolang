//! The checker accepts examples/fees.tl (Tempo's fee manager and fee AMM)
//! and rejects each mutation of it with the right error kind, operation,
//! invariant and alias case. Canaries are checked on two threads: one check
//! of fees.tl discharges about 4,400 proof obligations.

use tempolang::check::check;
use tempolang::parse::parse;

const FEES: &str = include_str!("../examples/fees.tl");

#[test]
fn checker_accepts_fees() {
    let prog = parse(FEES).expect("fees.tl parses");
    let res = check(&prog);
    for d in &res.diags {
        eprintln!("fees.tl:{d}");
    }
    assert!(res.ok());
    let s = res.stats;
    eprintln!(
        "checker: fees.tl accepted: {} ops, {} alias cases, {} paths, {} proof obligations",
        s.ops, s.alias_cases, s.paths, s.obligations
    );
    assert_eq!((s.ops, s.alias_cases, s.paths, s.obligations), (8, 235, 339, 4388));
    // The reference's six ABI mutators and its two protocol hooks.
    for name in [
        "set_validator_token",
        "set_user_token",
        "distribute_fees",
        "mint",
        "burn",
        "rebalance_swap",
        "collect_fee_pre_tx",
        "collect_fee_post_tx",
    ] {
        assert!(prog.op(name).is_some(), "{name}");
    }
}

#[path = "common/fees_canaries.rs"]
mod fees_canaries;
use fees_canaries::{CANARIES, Canary, PARSE_CANARIES};

fn run_canary(c: &Canary) -> Result<String, String> {
    if FEES.matches(c.find).count() != 1 {
        return Err(format!("canary '{}' must match once", c.name));
    }
    let src = FEES.replace(c.find, c.replace);
    let prog = parse(&src).map_err(|d| format!("canary '{}' does not parse: {d}", c.name))?;
    let d = check(&prog).diags;
    let ok = d.len() == 1
        && d[0].kind == c.kind
        && d[0].op == c.op
        && d[0].invariant == c.invariant
        && d[0].aliasing.contains(c.aliasing);
    if ok {
        Ok(format!("canary rejected: {}\n  {}", c.name, d[0]))
    } else {
        Err(format!(
            "canary '{}': expected error[{}] in op {} ({}), got {:?}",
            c.name,
            c.kind.name(),
            c.op,
            c.invariant,
            d
        ))
    }
}

#[test]
fn fees_mutation_canaries_are_rejected_with_the_right_error() {
    let (a, b) = CANARIES.split_at(CANARIES.len() / 2);
    let results: Vec<Result<String, String>> = std::thread::scope(|s| {
        let h = s.spawn(|| a.iter().map(run_canary).collect::<Vec<_>>());
        let mut r: Vec<_> = b.iter().map(run_canary).collect();
        let mut first = h.join().expect("canary thread");
        first.append(&mut r);
        first
    });
    let mut caught = 0;
    for r in results {
        match r {
            Ok(m) => {
                eprintln!("{m}");
                caught += 1;
            }
            Err(m) => panic!("{m}"),
        }
    }
    for (name, find, replace, kind) in PARSE_CANARIES {
        assert_eq!(FEES.matches(find).count(), 1, "canary '{name}' must match once");
        match parse(&FEES.replace(find, replace)) {
            Ok(_) => panic!("canary '{name}': expected a parse failure"),
            Err(d) => assert_eq!(d.kind, *kind, "canary '{name}': {d}"),
        }
        caught += 1;
    }
    let total = CANARIES.len() + PARSE_CANARIES.len();
    eprintln!("fees canaries: {caught}/{total} rejected with the expected error");
    assert_eq!(caught, 27);
}

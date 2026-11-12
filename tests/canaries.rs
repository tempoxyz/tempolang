//! The checker accepts examples/tip20_core.tl, and rejects each mutation of
//! it with the right error kind, operation, invariant and alias case.

use tempolang::check::check;
use tempolang::diag::Kind;
use tempolang::parse::parse;

const BASE: &str = include_str!("../examples/tip20_core.tl");

#[test]
fn checker_accepts_tip20_core() {
    let prog = parse(BASE).expect("tip20_core.tl parses");
    let res = check(&prog);
    for d in &res.diags {
        eprintln!("tip20_core.tl:{d}");
    }
    assert!(res.ok());
    let s = res.stats;
    eprintln!(
        "checker: tip20_core.tl accepted: {} ops, {} alias cases, {} paths, {} proof obligations",
        s.ops, s.alias_cases, s.paths, s.obligations
    );
    // The same counts the Zig checker reports.
    assert_eq!((s.ops, s.alias_cases, s.paths, s.obligations), (6, 12, 17, 68));
}

struct Canary {
    name: &'static str,
    find: &'static str,
    replace: &'static str,
    kind: Kind,
    op: &'static str,
    invariant: &'static str,
    /// Substring the diagnostic's alias case must contain.
    aliasing: &'static str,
}

const CANARIES: &[Canary] = &[
    Canary {
        name: "transfer drops its balance require",
        find: "amount: u256) {\n    require amount <= balance[from] else InsufficientBalance;\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        replace: "amount: u256) {\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        kind: Kind::Underflow,
        op: "transfer",
        invariant: "",
        aliasing: "from != to",
    },
    Canary {
        name: "transfer credits the recipient twice",
        find: "    balance[to] += amount;\n}\n\nop mint",
        replace: "    balance[to] += amount;\n    balance[to] += amount;\n}\n\nop mint",
        kind: Kind::Conservation,
        op: "transfer",
        invariant: "conserve",
        aliasing: "",
    },
    Canary {
        name: "transfer caches both balances and forgets from == to",
        find: "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        replace: "    let from_before = balance[from];\n    let to_before = balance[to];\n    balance[from] = from_before - amount;\n    balance[to] = to_before + amount;\n}\n\nop mint",
        kind: Kind::Conservation,
        op: "transfer",
        invariant: "conserve",
        aliasing: "from == to",
    },
    Canary {
        name: "mint without the supply cap check",
        find: "    require amount <= supply_cap - total_supply else SupplyCapExceeded;\n",
        replace: "",
        kind: Kind::Overflow,
        op: "mint",
        invariant: "",
        aliasing: "",
    },
    Canary {
        name: "mint bounded by max_u128 instead of supply_cap",
        find: "amount <= supply_cap - total_supply else",
        replace: "amount <= max_u128 - total_supply else",
        kind: Kind::Invariant,
        op: "mint",
        invariant: "supply_bound",
        aliasing: "",
    },
    Canary {
        name: "mint credits without raising total_supply",
        find: "    total_supply += amount;\n    balance[to] += amount;\n",
        replace: "    balance[to] += amount;\n",
        kind: Kind::Conservation,
        op: "mint",
        invariant: "conserve",
        aliasing: "",
    },
    Canary {
        name: "burn leaves total_supply unchanged",
        find: "    balance[from] -= amount;\n    total_supply -= amount;\n",
        replace: "    balance[from] -= amount;\n",
        kind: Kind::Conservation,
        op: "burn",
        invariant: "conserve",
        aliasing: "",
    },
    Canary {
        name: "transfer_from decrements the allowance with swapped keys",
        find: "allowance[from][spender] -= amount",
        replace: "allowance[spender][from] -= amount",
        kind: Kind::Underflow,
        op: "transfer_from",
        invariant: "",
        aliasing: "spender != from",
    },
    Canary {
        name: "transfer_from decrements an unchecked allowance",
        find: "    require amount <= allowance[from][spender] else InsufficientAllowance;\n",
        replace: "",
        kind: Kind::Underflow,
        op: "transfer_from",
        invariant: "",
        aliasing: "",
    },
    Canary {
        name: "transfer_from checks the balance after writing the allowance",
        find: "    require amount <= balance[from] else InsufficientBalance;\n    if allowance[from][spender] != max_u256 {\n        allowance[from][spender] -= amount;\n    }\n",
        replace: "    if allowance[from][spender] != max_u256 {\n        allowance[from][spender] -= amount;\n    }\n    require amount <= balance[from] else InsufficientBalance;\n",
        kind: Kind::RequireAfterEffect,
        op: "transfer_from",
        invariant: "",
        aliasing: "",
    },
    Canary {
        name: "set_supply_cap without the max_u128 bound",
        find: "    require cap <= max_u128 else SupplyCapExceeded;\n",
        replace: "",
        kind: Kind::Invariant,
        op: "set_supply_cap",
        invariant: "cap_bound",
        aliasing: "",
    },
];

#[test]
fn mutation_canaries_are_rejected_with_the_right_error() {
    assert_eq!(CANARIES.len(), 11);
    let mut caught = 0;
    for c in CANARIES {
        // The mutation must apply to exactly one place in the real program.
        assert_eq!(BASE.matches(c.find).count(), 1, "canary '{}' must match once", c.name);
        let src = BASE.replace(c.find, c.replace);
        let prog = parse(&src).unwrap_or_else(|d| panic!("canary '{}' does not parse: {d}", c.name));
        let res = check(&prog);
        let d = &res.diags;
        let ok = d.len() == 1
            && d[0].kind == c.kind
            && d[0].op == c.op
            && d[0].invariant == c.invariant
            && d[0].aliasing.contains(c.aliasing);
        if !ok {
            let got: Vec<String> = d.iter().map(|x| format!("  {x}")).collect();
            panic!(
                "canary '{}': expected error[{}] in op {} (invariant '{}', aliasing '{}'), got {} diagnostic(s):\n{}",
                c.name,
                c.kind.name(),
                c.op,
                c.invariant,
                c.aliasing,
                d.len(),
                got.join("\n")
            );
        }
        eprintln!("canary rejected: {}\n  {}", c.name, d[0]);
        caught += 1;
    }
    eprintln!("canaries: {caught}/{} rejected with the expected error", CANARIES.len());
}

#[test]
fn parser_and_checker_reject_ill_formed_programs() {
    let bad = [
        ("ledger x; state b: map[address] u256; op f(a: u256) { b[a] = 1; }", Kind::Type),
        ("ledger x; state t: u256; op f(v: u256) { v = 1; }", Kind::Type),
        ("ledger x; state t: u256; invariant i: t != 0;", Kind::Syntax),
        ("ledger x; state t: u256; op f() { t = q; }", Kind::Name),
        ("ledger x; state sum: u256;", Kind::Name),
    ];
    for (src, kind) in bad {
        match parse(src) {
            Ok(_) => panic!("expected a parse failure: {src}"),
            Err(d) => assert_eq!(d.kind, kind, "{src}: {d}"),
        }
    }
    // Genesis: an invariant false in the all-zero state.
    let prog = parse("ledger x; state t: u256; invariant i: t >= 1;").unwrap();
    let res = check(&prog);
    assert_eq!(res.diags.len(), 1);
    assert_eq!(res.diags[0].kind, Kind::Genesis);
}

#[test]
fn diagnostics_render_like_the_readme() {
    let src = BASE.replace(
        "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        "    let from_before = balance[from];\n    let to_before = balance[to];\n    balance[from] = from_before - amount;\n    balance[to] = to_before + amount;\n}\n\nop mint",
    );
    let res = check(&parse(&src).unwrap());
    assert_eq!(
        res.diags[0].to_string(),
        "34: error[conservation]: op `transfer` breaks invariant `conserve` (sum(balance) == total_supply): sum(balance) changes by amount but total_supply changes by 0\n    aliasing: from == to"
    );
}

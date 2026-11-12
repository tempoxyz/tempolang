//! More mutation canaries on examples/tip20_core.tl. Each mutation is a bug
//! a person could plausibly write; the checker must reject the mutated
//! operation with the expected error kind (and invariant and alias case when
//! they matter). A second list holds mutations the checker is expected to
//! ACCEPT because they break no declared invariant: they document its blind
//! spots (allowance semantics are not invariants in v0), so a change that
//! starts rejecting them is noticed too.

use tempolang::check::check;
use tempolang::diag::Kind;
use tempolang::parse::parse;

const BASE: &str = include_str!("../examples/tip20_core.tl");

/// (name, find, replace, kind, op, invariant, aliasing substring)
type Canary = (&'static str, &'static str, &'static str, Kind, &'static str, &'static str, &'static str);

const CANARIES: &[Canary] = &[
    (
        "transfer checks the recipient's balance instead of the sender's",
        "amount: u256) {\n    require amount <= balance[from] else InsufficientBalance;\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        "amount: u256) {\n    require amount <= balance[to] else InsufficientBalance;\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        Kind::Underflow,
        "transfer",
        "",
        "from != to",
    ),
    (
        "transfer checks the balance only when from != to",
        "amount: u256) {\n    require amount <= balance[from] else InsufficientBalance;\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        "amount: u256) {\n    if from != to {\n        require amount <= balance[from] else InsufficientBalance;\n    }\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        Kind::Underflow,
        "transfer",
        "",
        "from == to",
    ),
    (
        "transfer credits before it checks",
        "amount: u256) {\n    require amount <= balance[from] else InsufficientBalance;\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        "amount: u256) {\n    balance[to] += amount;\n    require amount <= balance[from] else InsufficientBalance;\n    balance[from] -= amount;\n}\n\nop mint",
        Kind::Overflow,
        "transfer",
        "",
        "",
    ),
    (
        "transfer moves amount + 1 after checking amount",
        "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        "    balance[from] -= amount + 1;\n    balance[to] += amount + 1;\n}\n\nop mint",
        Kind::Underflow,
        "transfer",
        "",
        "",
    ),
    (
        "mint overwrites the balance instead of adding",
        "    total_supply += amount;\n    balance[to] += amount;\n",
        "    total_supply += amount;\n    balance[to] = amount;\n",
        Kind::Conservation,
        "mint",
        "conserve",
        "",
    ),
    (
        "mint bounded by the cap alone, not the headroom",
        "amount <= supply_cap - total_supply else",
        "amount <= supply_cap else",
        Kind::Invariant,
        "mint",
        "supply_bound",
        "",
    ),
    (
        "mint with an off-by-one headroom",
        "amount <= supply_cap - total_supply else",
        "amount <= supply_cap - total_supply + 1 else",
        Kind::Invariant,
        "mint",
        "supply_bound",
        "",
    ),
    (
        "burn checks total_supply instead of the balance",
        "amount: u256) {\n    require amount <= balance[from] else InsufficientBalance;\n    balance[from] -= amount;\n    total_supply -= amount;",
        "amount: u256) {\n    require amount <= total_supply else InsufficientBalance;\n    balance[from] -= amount;\n    total_supply -= amount;",
        Kind::Underflow,
        "burn",
        "",
        "",
    ),
    (
        "burn lowers total_supply but not the balance",
        "    balance[from] -= amount;\n    total_supply -= amount;\n",
        "    total_supply -= amount;\n",
        Kind::Conservation,
        "burn",
        "conserve",
        "",
    ),
    (
        "approve adds to the allowance",
        "allowance[owner][spender] = amount;",
        "allowance[owner][spender] += amount;",
        Kind::Overflow,
        "approve",
        "",
        "",
    ),
    (
        "transfer_from checks the allowance with swapped keys",
        "require amount <= allowance[from][spender] else",
        "require amount <= allowance[spender][from] else",
        Kind::Underflow,
        "transfer_from",
        "",
        "spender != from",
    ),
    (
        "transfer_from debits the spender",
        "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop set_supply_cap",
        "    balance[spender] -= amount;\n    balance[to] += amount;\n}\n\nop set_supply_cap",
        Kind::Underflow,
        "transfer_from",
        "",
        "spender != from",
    ),
    (
        "set_supply_cap without the supply check",
        "    require cap >= total_supply else InvalidSupplyCap;\n",
        "",
        Kind::Invariant,
        "set_supply_cap",
        "supply_bound",
        "",
    ),
    (
        "set_supply_cap with a strict bound one too high",
        "require cap <= max_u128 else",
        "require cap <= max_u128 + 1 else",
        Kind::Invariant,
        "set_supply_cap",
        "cap_bound",
        "",
    ),
    (
        "conservation dropped: credits are no longer bounded by total_supply",
        "invariant conserve: sum(balance) == total_supply;\n",
        "",
        Kind::Overflow,
        "transfer",
        "",
        "",
    ),
    (
        "supply bound dropped: mint's headroom can underflow",
        "invariant supply_bound: total_supply <= supply_cap;\n",
        "",
        Kind::Underflow,
        "mint",
        "",
        "",
    ),
];

/// Wrong in spirit but invisible to v0's invariants: accepted.
const BLIND_SPOTS: &[(&str, &str, &str)] = &[
    (
        "transfer_from decrements only an infinite allowance",
        "if allowance[from][spender] != max_u256 {",
        "if allowance[from][spender] == max_u256 {",
    ),
    ("approve writes the reverse pair", "allowance[owner][spender] = amount;", "allowance[spender][owner] = amount;"),
    (
        "transfer_from credits the sender back",
        "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop set_supply_cap",
        "    balance[from] -= amount;\n    balance[from] += amount;\n}\n\nop set_supply_cap",
    ),
];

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

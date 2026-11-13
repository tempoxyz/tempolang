//! Two-state specs (docs/ARCHITECTURE.md): ensures and modifies clauses close the
//! checker's allowance blind spot. tip20_core.tl with specs is accepted, each
//! documented blind-spot mutation is rejected with error[ensures], and a
//! random run through the interpreter evaluates every clause on real pre- and
//! post-states, so the specs the checker proves are also observed to hold.

use tempolang::ast::{Atom, Expr, KeyRef, Program, SpecExpr, Ty};
use tempolang::check::check;
use tempolang::diag::Kind;
use tempolang::interp::{Interp, Key, Outcome, State};
use tempolang::num::{I512, U256};
use tempolang::parse::parse;

const BASE: &str = include_str!("../examples/tip20_core.tl");

/// Clauses inserted after each op's parameter list.
const SPECS: &[(&str, &str)] = &[
    (
        "op transfer(from: address, to: address, amount: u256)",
        "
    modifies balance[from], balance[to];
    ensures balance[from] == old(balance[from]) - amount when from != to;
    ensures balance[to] == old(balance[to]) + amount when from != to;
    ensures balance[from] == old(balance[from]) when from == to;
",
    ),
    (
        "op mint(to: address, amount: u256)",
        "
    modifies total_supply, balance[to];
    ensures balance[to] == old(balance[to]) + amount && total_supply == old(total_supply) + amount;
",
    ),
    (
        "op burn(from: address, amount: u256)",
        "
    modifies balance[from], total_supply;
    ensures balance[from] == old(balance[from]) - amount && total_supply == old(total_supply) - amount;
",
    ),
    (
        "op approve(owner: address, spender: address, amount: u256)",
        "
    modifies allowance[owner][spender];
    ensures allowance[owner][spender] == amount;
",
    ),
    (
        "op transfer_from(spender: address, from: address, to: address, amount: u256)",
        "
    modifies allowance[from][spender], balance[from], balance[to];
    ensures allowance[from][spender] == old(allowance[from][spender]) - amount
        when old(allowance[from][spender]) != max_u256;
    ensures allowance[from][spender] == max_u256 when old(allowance[from][spender]) == max_u256;
    ensures balance[from] == old(balance[from]) - amount when from != to;
    ensures balance[to] == old(balance[to]) + amount when from != to;
    ensures balance[from] == old(balance[from]) when from == to;
",
    ),
    (
        "op set_supply_cap(cap: u256)",
        "
    modifies supply_cap;
    ensures supply_cap == cap;
",
    ),
];

/// The blind spots of tests/canaries_more.rs (lane/soundness), each with the
/// op it must now be rejected in.
const BLIND_SPOTS: &[(&str, &str, &str, &str)] = &[
    (
        "transfer_from decrements only an infinite allowance",
        "if allowance[from][spender] != max_u256 {",
        "if allowance[from][spender] == max_u256 {",
        "transfer_from",
    ),
    (
        "approve writes the reverse pair",
        "allowance[owner][spender] = amount;",
        "allowance[spender][owner] = amount;",
        "approve",
    ),
    (
        "transfer_from credits the sender back",
        "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop set_supply_cap",
        "    balance[from] -= amount;\n    balance[from] += amount;\n}\n\nop set_supply_cap",
        "transfer_from",
    ),
];

fn with_specs(src: &str) -> String {
    let mut out = src.to_string();
    for (head, clauses) in SPECS {
        assert_eq!(out.matches(head).count(), 1, "op header '{head}' must match once");
        out = out.replace(head, &format!("{head}{}", clauses.trim_end()));
    }
    out
}

#[test]
fn tip20_core_with_specs_is_accepted() {
    let prog = parse(&with_specs(BASE)).expect("specs parse");
    let res = check(&prog);
    for d in &res.diags {
        eprintln!("{d}");
    }
    assert!(res.ok());
    let n: usize = prog.ops.iter().map(|o| o.ensures.len()).sum();
    assert_eq!(n, 12);
    eprintln!(
        "ensures: tip20_core.tl with {n} ensures clauses accepted: {} paths, {} proof obligations",
        res.stats.paths, res.stats.obligations
    );
}

#[test]
fn blind_spots_are_rejected_by_ensures() {
    let spec = with_specs(BASE);
    let mut closed = 0;
    for &(name, find, replace, op) in BLIND_SPOTS {
        // Still accepted without specs: the blind spot is real.
        assert!(check(&parse(&BASE.replace(find, replace)).unwrap()).ok(), "'{name}' rejected without specs");
        assert_eq!(spec.matches(find).count(), 1, "'{name}' must match once");
        let res = check(&parse(&spec.replace(find, replace)).unwrap());
        let hit = res.diags.iter().find(|d| d.op == op).unwrap_or_else(|| panic!("'{name}': {op} accepted"));
        eprintln!("ensures: '{name}' rejected:\n  {hit}");
        assert_eq!(hit.kind, Kind::Ensures, "'{name}': {hit}");
        assert_eq!(res.diags.len(), 1, "'{name}': only {op} is rejected: {:?}", res.diags);
        closed += 1;
    }
    eprintln!("ensures: {closed}/{} blind spots closed", BLIND_SPOTS.len());
}

#[test]
fn modifies_alone_catches_the_reverse_pair() {
    let (find, replace) = ("allowance[owner][spender] = amount;", "allowance[spender][owner] = amount;");
    let spec = with_specs(BASE).replace("\n    ensures allowance[owner][spender] == amount;", "");
    assert!(check(&parse(&spec).unwrap()).ok());
    let res = check(&parse(&spec.replace(find, replace)).unwrap());
    let d = &res.diags[0];
    assert_eq!((d.kind, d.op.as_str(), d.aliasing.as_str()), (Kind::Modifies, "approve", "owner != spender"), "{d}");
    assert!(d.message.contains("allowance[spender][owner]"), "{d}");
}

fn one_op(header_and_clauses: &str, body: &str) -> Vec<tempolang::diag::Diag> {
    let src = format!(
        "ledger t;\nstate balance: map[address] u256;\nstate allowance: map[address][address] u256;\n\
         state total_supply: u256;\ninvariant conserve: sum(balance) == total_supply;\n\
         {header_and_clauses}\n{{\n{body}\n}}\n"
    );
    check(&parse(&src).unwrap_or_else(|d| panic!("{d}\n{src}"))).diags
}

const TRANSFER: &str = "    require amount <= balance[from] else InsufficientBalance;
    balance[from] -= amount;
    balance[to] += amount;";

#[test]
fn aliasing_from_equals_to_needs_its_own_case() {
    let head = "op transfer(from: address, to: address, amount: u256)";
    // Unguarded, the credit fails when from == to (the debit cancels it).
    let d = one_op(&format!("{head}\n    ensures balance[to] == old(balance[to]) + amount;"), TRANSFER);
    assert_eq!(d.len(), 1);
    assert_eq!((d[0].kind, d[0].aliasing.as_str()), (Kind::Ensures, "from == to"), "{}", d[0]);
    // Guarded by the alias case, it is proved.
    let d = one_op(
        &format!(
            "{head}\n    ensures balance[to] == old(balance[to]) + amount when from != to;\n    \
             ensures balance[to] == old(balance[to]) when from == to;"
        ),
        TRANSFER,
    );
    assert!(d.is_empty(), "{d:?}");
    // An address atom as a goal decides per alias case.
    let d = one_op(&format!("{head}\n    ensures from != to;"), TRANSFER);
    assert_eq!((d[0].kind, d[0].aliasing.as_str()), (Kind::Ensures, "from == to"));
}

const TRANSFER_FROM: &str = "    require amount <= allowance[from][spender] else InsufficientAllowance;
    if allowance[from][spender] != max_u256 {
        allowance[from][spender] -= amount;
    }";

#[test]
fn infinite_allowance_path_is_checked_separately() {
    let head = "op spend(spender: address, from: address, amount: u256)";
    // Unguarded decrement: false on the infinite path (the else branch).
    let d = one_op(
        &format!("{head}\n    ensures allowance[from][spender] == old(allowance[from][spender]) - amount;"),
        TRANSFER_FROM,
    );
    assert_eq!(d.len(), 1);
    assert_eq!(d[0].kind, Kind::Ensures);
    assert!(d[0].path.ends_with("-> else"), "{}", d[0]);
    // The then branch's != condition is split into < and >, so the guard
    // old == max_u256 is contradictory there and the clause is proved.
    let d = one_op(
        &format!(
            "{head}\n    ensures allowance[from][spender] == old(allowance[from][spender]) when old(allowance[from][spender]) == max_u256;"
        ),
        TRANSFER_FROM,
    );
    assert!(d.is_empty(), "{d:?}");
    // A weaker, inequality form holds on both paths.
    let d = one_op(
        &format!("{head}\n    ensures allowance[from][spender] <= old(allowance[from][spender]);"),
        TRANSFER_FROM,
    );
    assert!(d.is_empty(), "{d:?}");
}

#[test]
fn disequality_goals_and_scalars() {
    let head = "op mint(to: address, amount: u256)";
    let body = "    require amount > 0 else Zero;\n    require amount <= max_u256 - total_supply else Cap;\n    \
                total_supply += amount;\n    balance[to] += amount;";
    let d = one_op(
        &format!("{head}\n    ensures total_supply != old(total_supply) && total_supply > old(total_supply);"),
        body,
    );
    assert!(d.is_empty(), "{d:?}");
    // Without the amount > 0 require the disequality is not provable.
    let body0 = body.replace("    require amount > 0 else Zero;\n", "");
    let d = one_op(&format!("{head}\n    ensures total_supply != old(total_supply);"), &body0);
    assert_eq!(d[0].kind, Kind::Ensures);
    // A false clause is rejected, a clause on an untouched cell needs no write.
    let d = one_op(&format!("{head}\n    ensures total_supply == old(total_supply) + amount + 1;"), body);
    assert_eq!(d[0].kind, Kind::Ensures);
    assert!(d[0].message.contains("total_supply == old(total_supply) + amount + 1"), "{}", d[0]);
}

#[test]
fn modifies_frames() {
    let head = "op mint(to: address, amount: u256)";
    let body = "    require amount <= max_u256 - total_supply else Cap;\n    total_supply += amount;\n    balance[to] += amount;";
    assert!(one_op(&format!("{head}\n    modifies total_supply, balance;"), body).is_empty());
    let d = one_op(&format!("{head}\n    modifies balance[to];"), body);
    assert_eq!(d[0].kind, Kind::Modifies);
    assert!(d[0].message.contains("total_supply"), "{}", d[0]);
    // A write that provably leaves the value unchanged is not a change.
    let d = one_op(
        &format!("{head}\n    modifies total_supply;"),
        "    balance[to] = balance[to];\n    total_supply += 0;",
    );
    assert!(d.is_empty(), "{d:?}");
}

#[test]
fn spec_syntax_errors() {
    let bad = |s: &str| parse(&format!("ledger t;\nstate x: u256;\n{s}")).unwrap_err();
    assert_eq!(bad("op f(a: u256) { x = old(x); }").kind, Kind::Syntax);
    assert_eq!(bad("op f(a: u256) ensures y == 1; { x = a; }").kind, Kind::Name);
    assert_eq!(bad("op f(a: u256) modifies y; { x = a; }").kind, Kind::Name);
    assert_eq!(bad("op f(a: u256) ensures x == a { x = a; }").kind, Kind::Syntax);
    assert_eq!(bad("state old: u256;").kind, Kind::Name);
}

#[test]
fn specs_do_not_change_the_code() {
    let base = parse(BASE).unwrap();
    let spec = parse(&with_specs(BASE)).unwrap();
    for (a, b) in base.ops.iter().zip(&spec.ops) {
        let ta: Vec<&str> = a.body.iter().map(|s| s.text.as_str()).collect();
        let tb: Vec<&str> = b.body.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(ta, tb);
    }
    assert_eq!(base.exprs.len(), spec.exprs.len());
    let (ca, cb) = (tempolang::x86::compile(&base).unwrap(), tempolang::x86::compile(&spec).unwrap());
    assert_eq!(ca.code, cb.code);
}

// --- the specs, evaluated on real runs ------------------------------------------------

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }

    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
}

/// The interpreter's cell for a state and key parameters.
/// Key terms resolve as the interpreter's do; a state cell key reads the
/// pre-state.
fn key(prog: &Program, args: &[U256], pre: &State, state: u8, k0: KeyRef, k1: KeyRef) -> Key {
    let arg = |k: KeyRef| match k {
        KeyRef::None => U256::ZERO,
        KeyRef::Param(p) => args[p as usize],
        KeyRef::Const(c) => prog.consts[c as usize].value,
        KeyRef::Cell { state, key } => pre.get(&Key { state, k0: args[key as usize], k1: U256::ZERO }),
    };
    Key { state, k0: arg(k0), k1: arg(k1) }
}

fn eval(prog: &Program, args: &[U256], pre: &State, post: &State, id: u32) -> I512 {
    let SpecExpr { expr, old } = prog.spec_exprs[id as usize];
    let st = if old { pre } else { post };
    match expr {
        Expr::Lit(v) => I512::from_u256(v),
        Expr::Param(p) => I512::from_u256(args[p as usize]),
        Expr::Scalar(s) => I512::from_u256(st.get(&Key::scalar(s))),
        Expr::Map(m) => I512::from_u256(st.get(&key(prog, args, pre, m.state, m.k0, m.k1))),
        Expr::Add(l, r) => eval(prog, args, pre, post, l).checked_add(eval(prog, args, pre, post, r)).unwrap(),
        Expr::Sub(l, r) => eval(prog, args, pre, post, l).checked_sub(eval(prog, args, pre, post, r)).unwrap(),
        Expr::Local(_) | Expr::Sum(_) => unreachable!(),
    }
}

fn holds(prog: &Program, args: &[U256], pre: &State, post: &State, cond: &[Atom]) -> bool {
    cond.iter().all(|a| match *a {
        Atom::Addr { eq, a, b } => (args[a as usize] == args[b as usize]) == eq,
        Atom::Cmp { op: c, l, r } => c.holds(eval(prog, args, pre, post, l), eval(prog, args, pre, post, r)),
    })
}

/// The first spec violation of a random run, as "op: clause".
fn run_specs(src: &str, seed: u64, n: usize) -> Option<String> {
    let prog = parse(src).unwrap();
    let mut it = Interp::new(&prog);
    let mut r = Rng(seed);
    for _ in 0..n {
        let oi = r.below(prog.ops.len() as u64) as usize;
        let op = &prog.ops[oi];
        let args: Vec<U256> = op
            .params
            .iter()
            .map(|p| match p.ty {
                Ty::Address => U256::from_u64(1 + r.below(3)),
                Ty::U256 => match r.below(6) {
                    0 => U256::ZERO,
                    1 => U256::MAX,
                    2 => U256::MAX_U128,
                    _ => U256::from_u64(r.below(50)),
                },
                Ty::U64 | Ty::Bytes32 => U256::from_u64(r.below(3)),
            })
            .collect();
        let pre = it.state.clone();
        if it.call(oi, &args) != Outcome::Ok {
            continue;
        }
        let post = &it.state;
        for e in &op.ensures {
            if holds(&prog, &args, &pre, post, &e.guard) && !holds(&prog, &args, &pre, post, &e.goal) {
                return Some(format!("{}: {}", op.name, e.text));
            }
        }
        if let Some(locs) = &op.modifies {
            let covered = |k: &Key| {
                locs.iter().any(|l| {
                    l.state == k.state && (l.k0 == KeyRef::None || key(&prog, &args, &pre, l.state, l.k0, l.k1) == *k)
                })
            };
            for k in pre.cells.keys().chain(post.cells.keys()) {
                if pre.get(k) != post.get(k) && !covered(k) {
                    return Some(format!("{}: modifies", op.name));
                }
            }
        }
    }
    None
}

#[test]
fn specs_hold_on_random_runs_and_mutations_break_them() {
    let spec = with_specs(BASE);
    for seed in 1..=8u64 {
        assert_eq!(run_specs(&spec, seed * 0x9e37_79b9, 4000), None, "seed {seed}");
    }
    // The dynamic evaluator sees each blind-spot mutation break a clause.
    for &(name, find, replace, _) in BLIND_SPOTS {
        let src = spec.replace(find, replace);
        let found = (1..=8u64).find_map(|s| run_specs(&src, s * 0x9e37_79b9, 4000));
        eprintln!("ensures: '{name}' observed: {found:?}");
        assert!(found.is_some(), "'{name}' never broke a clause at run time");
    }
}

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

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }
    fn below(&mut self, n: usize) -> usize {
        ((self.next() as u128 * n as u128) >> 64) as usize
    }
    fn chance(&mut self, num: usize, den: usize) -> bool {
        self.below(den) < num
    }
    fn pick<'a>(&mut self, xs: &[&'a str]) -> &'a str {
        xs[self.below(xs.len())]
    }
}

fn env_u64(name: &str) -> Option<u64> {
    let v = std::env::var(name).ok()?;
    let v = v.trim();
    match v.strip_prefix("0x") {
        Some(h) => u64::from_str_radix(h, 16).ok(),
        None => v.parse().ok(),
    }
}

// --- program generator --------------------------------------------------------

const SCALARS: [&str; 3] = ["s0", "s1", "s2"];
const ADDRS: [&str; 3] = ["p", "q", "r"];
const NUMS: [&str; 2] = ["x", "y"];
const LITS: [&str; 7] = ["0", "1", "2", "1000", "max_u128", "max_u256", "340282366920938463463374607431768211456"];

/// The invariants a program may declare; every one holds in the all-zero state.
const INVARIANTS: [(&str, usize); 11] = [
    ("sum(m) == s0", 70),
    ("s0 <= s1", 50),
    ("s1 <= max_u128", 40),
    ("s2 <= s1", 20),
    ("s0 + s2 <= s1", 15),
    ("sum(a) == s2", 25),
    ("s1 - s0 >= 0", 10),
    ("s0 <= 1000", 8),
    ("s2 + s1 <= max_u256", 15),
    ("sum(m) == s1", 10),
    ("s0 - s1 <= 5", 10),
];

struct Gen<'r> {
    r: &'r mut Rng,
    /// Address and u256 parameters of the current op.
    addrs: usize,
    nums: usize,
    locals: Vec<String>,
    op_index: usize,
}

impl Gen<'_> {
    fn addr(&mut self) -> &'static str {
        ADDRS[self.r.below(self.addrs)]
    }
    fn num(&mut self) -> &'static str {
        NUMS[self.r.below(self.nums)]
    }
    fn cell(&mut self) -> String {
        match self.r.below(3) {
            0 => SCALARS[self.r.below(3)].to_string(),
            1 => format!("m[{}]", self.addr()),
            _ => format!("a[{}][{}]", self.addr(), self.addr()),
        }
    }
    fn term(&mut self) -> String {
        match self.r.below(10) {
            0..=3 => self.num().to_string(),
            4 | 5 => self.r.pick(&LITS).to_string(),
            6 if !self.locals.is_empty() => self.locals[self.r.below(self.locals.len())].clone(),
            _ => self.cell(),
        }
    }
    fn expr(&mut self, depth: usize) -> String {
        if depth > 0 && self.r.chance(1, 3) {
            let op = if self.r.chance(1, 2) { "+" } else { "-" };
            format!("({} {} {})", self.expr(depth - 1), op, self.expr(depth - 1))
        } else {
            self.term()
        }
    }
    fn cmp(&mut self) -> String {
        let op = self.r.pick(&["<=", "<", ">=", ">", "==", "!="]);
        if self.addrs >= 2 && self.r.chance(1, 5) {
            let eq = if self.r.chance(1, 2) { "==" } else { "!=" };
            return format!("{} {} {}", ADDRS[0], eq, ADDRS[1 + self.r.below(self.addrs - 1)]);
        }
        // Mostly "amount <= something", the shape that guards writes.
        if self.r.chance(1, 2) {
            let e = self.expr(1);
            return format!("{} {} {}", self.num(), self.r.pick(&["<=", "<", "<=", "<="]), e);
        }
        format!("{} {} {}", self.expr(1), op, self.expr(1))
    }
    fn cond(&mut self) -> String {
        let mut c = self.cmp();
        if self.r.chance(1, 4) {
            c = format!("{c} && {}", self.cmp());
        }
        c
    }
    fn assign(&mut self) -> String {
        let target = self.cell();
        let op = self.r.pick(&["+=", "-=", "=", "+=", "-="]);
        let e = if self.r.chance(2, 3) { self.num().to_string() } else { self.expr(1) };
        format!("{target} {op} {e};")
    }
    fn let_(&mut self) -> String {
        let name = format!("v{}_{}", self.op_index, self.locals.len());
        let e = self.expr(1);
        self.locals.push(name.clone());
        format!("let {name} = {e};")
    }

    /// TIP-20-shaped bodies with random keys and amounts.
    fn template(&mut self) -> Vec<String> {
        let (k1, k2, k3) = (self.addr(), self.addr(), self.addr());
        let x = self.num();
        let s = SCALARS[self.r.below(3)];
        let t = SCALARS[self.r.below(3)];
        let lines: Vec<String> = match self.r.below(9) {
            0 => {
                vec![format!("require {x} <= m[{k1}] else E;"), format!("m[{k1}] -= {x};"), format!("m[{k2}] += {x};")]
            }
            1 => vec![format!("require {x} <= s1 - s0 else E;"), format!("s0 += {x};"), format!("m[{k1}] += {x};")],
            2 => vec![format!("require {x} <= m[{k1}] else E;"), format!("m[{k1}] -= {x};"), format!("s0 -= {x};")],
            3 => vec![format!("a[{k1}][{k2}] = {x};")],
            4 => vec![
                format!("require {x} <= a[{k1}][{k2}] else E;"),
                format!("require {x} <= m[{k1}] else E;"),
                format!("if a[{k1}][{k2}] != max_u256 {{ a[{k1}][{k2}] -= {x}; }}"),
                format!("m[{k1}] -= {x};"),
                format!("m[{k3}] += {x};"),
            ],
            5 => vec![
                format!("require {x} >= s0 else E;"),
                format!("require {x} <= max_u128 else E;"),
                format!("s1 = {x};"),
            ],
            6 => {
                let (b, c) = (format!("v{}_0", self.op_index), format!("v{}_1", self.op_index));
                self.locals.push(b.clone());
                self.locals.push(c.clone());
                vec![
                    format!("let {b} = m[{k1}];"),
                    format!("let {c} = m[{k2}];"),
                    format!("require {x} <= {b} else E;"),
                    format!("m[{k1}] = {b} - {x};"),
                    format!("m[{k2}] = {c} + {x};"),
                ]
            }
            7 => vec![format!("require {x} <= {s} else E;"), format!("{s} -= {x};"), format!("{t} += {x};")],
            _ => vec![
                format!("require {x} <= a[{k1}][{k2}] else E;"),
                format!("a[{k1}][{k2}] -= {x};"),
                format!("a[{k2}][{k3}] += {x};"),
                "s2 = s2;".to_string(),
            ],
        };
        lines
    }

    fn random_body(&mut self) -> Vec<String> {
        let mut lines = Vec::new();
        for _ in 0..self.r.below(3) {
            lines.push(format!("require {} else E;", self.cond()));
        }
        if self.r.chance(1, 3) {
            lines.push(self.let_());
        }
        for _ in 0..1 + self.r.below(3) {
            lines.push(self.assign());
        }
        if self.r.chance(1, 3) {
            let s = self.if_(2);
            lines.push(s);
        }
        lines
    }

    /// An if with assignments, possibly nested, else, or else-if.
    fn if_(&mut self, depth: usize) -> String {
        let c = self.cond();
        let mut then = self.assign();
        if depth > 0 && self.r.chance(1, 3) {
            then = format!("{then} {}", self.if_(depth - 1));
        }
        let mut s = format!("if {c} {{ {then} }}");
        match self.r.below(3) {
            0 => s += &format!(" else {{ {} }}", self.assign()),
            1 if depth > 0 => s += &format!(" else {}", self.if_(depth - 1)),
            _ => {}
        }
        s
    }

    fn mutate(&mut self, lines: &mut Vec<String>) {
        if lines.is_empty() {
            return;
        }
        let i = self.r.below(lines.len());
        match self.r.below(6) {
            0 if lines.len() > 1 && !lines[i].starts_with("let") => {
                lines.remove(i);
            }
            1 => {
                let dup = lines[i].clone();
                if !dup.starts_with("let") {
                    lines.insert(i, dup);
                }
            }
            2 => {
                // Swap one key for another address parameter.
                let from = self.addr();
                let to = self.addr();
                lines[i] = lines[i].replacen(&format!("[{from}]"), &format!("[{to}]"), 1);
            }
            3 => {
                let (a, b) = if self.r.chance(1, 2) { ("-=", "+=") } else { ("+=", "-=") };
                lines[i] = lines[i].replacen(a, b, 1);
            }
            4 => {
                // A comparison or a scalar for another of its kind.
                let pairs =
                    [("<=", "<"), ("<=", ">="), ("s1", "s2"), ("s0", "s1"), ("max_u128", "max_u256"), ("s0", "s2")];
                let (a, b) = pairs[self.r.below(pairs.len())];
                lines[i] = lines[i].replacen(a, b, 1);
            }
            _ => {
                let a = self.assign();
                lines.insert(lines.len(), a);
            }
        }
    }
}

fn gen_program(r: &mut Rng) -> String {
    let mut out = String::from(
        "ledger fuzz;\nstate m: map[address] u256;\nstate a: map[address][address] u256;\nstate s0: u256;\nstate s1: u256;\nstate s2: u256;\n",
    );
    let mut n = 0;
    for (i, (text, pct)) in INVARIANTS.iter().enumerate() {
        if r.below(100) < *pct {
            out += &format!("invariant i{i}: {text};\n");
            n += 1;
        }
    }
    let _ = n;
    let ops = 1 + r.below(3);
    for k in 0..ops {
        let addrs = 1 + r.below(3);
        let nums = 1 + r.below(2);
        let mut g = Gen { r, addrs, nums, locals: Vec::new(), op_index: k };
        let mut lines = if g.r.chance(3, 5) { g.template() } else { g.random_body() };
        if g.r.chance(1, 2) {
            g.mutate(&mut lines);
        }
        if g.r.chance(1, 5) {
            g.mutate(&mut lines);
        }
        let mut params: Vec<String> = Vec::new();
        for a in ADDRS.iter().take(addrs) {
            params.push(format!("{a}: address"));
        }
        for x in NUMS.iter().take(nums) {
            params.push(format!("{x}: u256"));
        }
        out += &format!("op op{k}({}) {{\n", params.join(", "));
        for l in &lines {
            out += &format!("    {l}\n");
        }
        out += "}\n";
    }
    out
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

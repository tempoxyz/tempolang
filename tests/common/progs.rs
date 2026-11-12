//! A seeded generator of random tl-ledger programs, shared by the fuzzers.
//!
//! Started from the checker fuzzer's generator (tests/fuzz_checker.rs on the
//! soundness lane): three maps and scalars, a random subset of invariants
//! (conservation included), and operations built from TIP-20-like templates
//! (mutated) or from scratch: requires, lets, ifs and =, +=, -= on scalars,
//! one- and two-key maps, with address parameters that alias.
//!
//! Added for the backend: lets declared inside branches and read after them
//! (a let in a skipped branch reads 0: the let-slot bug the review of
//! tempolang#1 found), deeper expressions (more frame temporaries), up to
//! four operations per program (several functions in one code buffer, stack
//! residue from one op's frame under the next one's), and else-if chains.
#![allow(dead_code)]

use super::Rng;

pub const SCALARS: [&str; 3] = ["s0", "s1", "s2"];
pub const ADDRS: [&str; 5] = ["p", "q", "r", "u", "w"];
pub const NUMS: [&str; 2] = ["x", "y"];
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
    fn local_name(&mut self) -> String {
        let name = format!("v{}_{}", self.op_index, self.locals.len());
        self.locals.push(name.clone());
        name
    }
    fn some_local(&mut self) -> Option<String> {
        if self.locals.is_empty() { None } else { Some(self.locals[self.r.below(self.locals.len())].clone()) }
    }
    fn cell(&mut self) -> String {
        match self.r.below(3) {
            0 => SCALARS[self.r.below(3)].to_string(),
            1 => format!("m[{}]", self.addr()),
            _ => format!("a[{}][{}]", self.addr(), self.addr()),
        }
    }
    fn term(&mut self) -> String {
        match self.r.below(11) {
            0..=3 => self.num().to_string(),
            4 | 5 => self.r.pick(&LITS).to_string(),
            6 | 7 if !self.locals.is_empty() => self.some_local().unwrap(),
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
        let d = if self.r.chance(1, 4) { 2 } else { 1 };
        format!("{} {} {}", self.expr(d), op, self.expr(1))
    }
    fn cond(&mut self) -> String {
        let mut c = self.cmp();
        if self.r.chance(1, 4) {
            c = format!("{c} && {}", self.cmp());
        }
        if self.r.chance(1, 10) {
            c = format!("{c} && {}", self.cmp());
        }
        c
    }
    fn assign(&mut self) -> String {
        let target = self.cell();
        let op = self.r.pick(&["+=", "-=", "=", "+=", "-="]);
        let e = match self.r.below(6) {
            0..=2 => self.num().to_string(),
            3 if !self.locals.is_empty() => self.some_local().unwrap(),
            _ => {
                let d = if self.r.chance(1, 3) { 2 } else { 1 };
                self.expr(d)
            }
        };
        format!("{target} {op} {e};")
    }
    fn let_(&mut self) -> String {
        let d = if self.r.chance(1, 3) { 2 } else { 1 };
        let e = self.expr(d);
        let name = self.local_name();
        format!("let {name} = {e};")
    }

    /// TIP-20-shaped bodies with random keys and amounts.
    fn template(&mut self) -> Vec<String> {
        let (k1, k2, k3) = (self.addr(), self.addr(), self.addr());
        let x = self.num();
        let s = SCALARS[self.r.below(3)];
        let t = SCALARS[self.r.below(3)];
        match self.r.below(13) {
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
                let b = self.local_name();
                let c = self.local_name();
                vec![
                    format!("let {b} = m[{k1}];"),
                    format!("let {c} = m[{k2}];"),
                    format!("require {x} <= {b} else E;"),
                    format!("m[{k1}] = {b} - {x};"),
                    format!("m[{k2}] = {c} + {x};"),
                ]
            }
            7 => vec![format!("require {x} <= {s} else E;"), format!("{s} -= {x};"), format!("{t} += {x};")],
            8 => vec![
                format!("require {x} <= a[{k1}][{k2}] else E;"),
                format!("a[{k1}][{k2}] -= {x};"),
                format!("a[{k2}][{k3}] += {x};"),
                "s2 = s2;".to_string(),
            ],
            9 | 10 => {
                // A let in a branch the path may skip, read after the if:
                // it must read 0 there, whatever an earlier call left in its
                // stack slot.
                let c = self.cond();
                let e = self.expr(1);
                let v = self.local_name();
                let mut lines = vec![format!("require {x} <= s1 - s0 else E;")];
                if self.r.chance(1, 2) {
                    let w = self.local_name();
                    lines.push(format!("if {c} {{ let {v} = {x}; }} else {{ let {w} = {e}; }}"));
                } else {
                    lines.push(format!("if {c} {{ let {v} = {x}; }}"));
                }
                lines.push(format!("s0 += {v};"));
                lines.push(format!("m[{k1}] += {v};"));
                lines
            }
            11 => {
                // Mint into a let computed in one branch or the other.
                let c = self.cond();
                let v = self.local_name();
                let w = self.local_name();
                vec![
                    format!("require {x} <= s1 - s0 else E;"),
                    format!("if {c} {{ let {v} = {x}; }} else {{ let {w} = {x}; }}"),
                    format!("s0 += {v} + {w};"),
                    format!("m[{k2}] += {v} + {w};"),
                ]
            }
            _ => {
                // A let in a nested branch read by a comparison.
                let c1 = self.cond();
                let c2 = self.cond();
                let e = self.expr(1);
                let v = self.local_name();
                vec![
                    format!("if {c1} {{ if {c2} {{ let {v} = {e}; }} }}"),
                    format!("if {v} == 0 {{ {s} = {s}; }} else {{ a[{k1}][{k3}] = {x}; }}"),
                ]
            }
        }
    }

    /// Many cells in one op: more than 16 slots puts cell pointers past a
    /// one-byte displacement, and long bodies need more frame temporaries.
    fn wide(&mut self) -> Vec<String> {
        let mut lines = Vec::new();
        for _ in 0..14 + self.r.below(10) {
            let (k1, k2) = (self.addr(), self.addr());
            let x = self.num();
            lines.push(match self.r.below(9) {
                0..=3 => format!("a[{k1}][{k2}] = {x};"),
                4 | 5 => format!("a[{k1}][{k2}] = a[{k2}][{k1}];"),
                6 | 7 if self.locals.len() < 8 => {
                    let v = self.local_name();
                    format!("let {v} = a[{k1}][{k2}];")
                }
                _ => {
                    let e = self.term();
                    format!("if a[{k1}][{k2}] < {e} {{ a[{k2}][{k1}] = {x}; }} else {{ m[{k1}] = m[{k1}]; }}")
                }
            });
        }
        lines
    }

    fn random_body(&mut self) -> Vec<String> {
        let mut lines = Vec::new();
        for _ in 0..self.r.below(3) {
            lines.push(format!("require {} else E{};", self.cond(), self.r.below(3)));
        }
        for _ in 0..self.r.below(3) {
            if self.r.chance(1, 2) {
                lines.push(self.let_());
            }
        }
        for _ in 0..1 + self.r.below(3) {
            lines.push(self.assign());
        }
        if self.r.chance(1, 2) {
            let s = self.if_(2);
            lines.push(s);
        }
        if self.r.chance(1, 3) {
            lines.push(self.assign());
        }
        lines
    }

    /// A branch body: assignments, maybe a let, maybe a nested if.
    fn block(&mut self, depth: usize) -> String {
        let mut parts = Vec::new();
        if self.r.chance(1, 3) {
            parts.push(self.let_());
        }
        parts.push(self.assign());
        if depth > 0 && self.r.chance(1, 3) {
            parts.push(self.if_(depth - 1));
        }
        parts.join(" ")
    }

    /// An if with assignments, possibly nested, else, or else-if.
    fn if_(&mut self, depth: usize) -> String {
        let c = self.cond();
        let then = self.block(depth);
        let mut s = format!("if {c} {{ {then} }}");
        match self.r.below(3) {
            0 => s += &format!(" else {{ {} }}", self.block(0)),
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
            0 if lines.len() > 1 && !lines[i].contains("let ") => {
                lines.remove(i);
            }
            1 => {
                let dup = lines[i].clone();
                if !dup.contains("let ") {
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
                lines.push(a);
            }
        }
    }
}

/// One random program over m: map[address] u256, a: map[address][address]
/// u256 and scalars s0, s1, s2.
pub fn gen_program(r: &mut Rng) -> String {
    let mut out = String::from(
        "ledger fuzz;\nstate m: map[address] u256;\nstate a: map[address][address] u256;\nstate s0: u256;\nstate s1: u256;\nstate s2: u256;\n",
    );
    for (i, (text, pct)) in INVARIANTS.iter().enumerate() {
        if r.below(100) < *pct {
            out += &format!("invariant i{i}: {text};\n");
        }
    }
    let ops = 1 + r.below(4);
    for k in 0..ops {
        let wide = r.chance(1, 8);
        let addrs = if wide { 4 + r.below(2) } else { 1 + r.below(3) };
        let nums = (1 + r.below(2)).min(6 - addrs);
        let mut g = Gen { r, addrs, nums, locals: Vec::new(), op_index: k };
        let mut lines = if wide {
            g.wide()
        } else if g.r.chance(3, 5) {
            g.template()
        } else {
            g.random_body()
        };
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

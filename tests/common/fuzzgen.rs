//! The random tl-ledger program generator of tests/fuzz_checker.rs, shared
//! with tests/selfhost_check.rs.
#![allow(dead_code)]

pub struct Rng(pub u64);

impl Rng {
    pub fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }
    pub fn below(&mut self, n: usize) -> usize {
        ((self.next() as u128 * n as u128) >> 64) as usize
    }
    pub fn chance(&mut self, num: usize, den: usize) -> bool {
        self.below(den) < num
    }
    pub fn pick<'a>(&mut self, xs: &[&'a str]) -> &'a str {
        xs[self.below(xs.len())]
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

pub fn gen_program(r: &mut Rng) -> String {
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

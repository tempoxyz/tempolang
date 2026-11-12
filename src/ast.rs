//! tl-ledger abstract syntax. Every program is a finite set of operations,
//! each a finite tree of statements: no loops, no recursion, no calls, so every
//! operation is total and runs a bounded number of steps by construction.

use crate::num::U256;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Ty {
    Address,
    U256,
}

impl Ty {
    pub fn name(self) -> &'static str {
        match self {
            Ty::Address => "address",
            Ty::U256 => "u256",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum StateKind {
    Scalar,
    /// map[address] u256
    Map1,
    /// map[address][address] u256
    Map2,
}

impl StateKind {
    pub fn keys(self) -> u8 {
        match self {
            StateKind::Scalar => 0,
            StateKind::Map1 => 1,
            StateKind::Map2 => 2,
        }
    }
}

#[derive(Clone, Debug)]
pub struct State {
    pub name: String,
    pub kind: StateKind,
    pub line: u32,
}

#[derive(Clone, Debug)]
pub struct Param {
    pub name: String,
    pub ty: Ty,
}

pub type ExprId = u32;

/// Sentinel for a missing key.
pub const NO_KEY: u8 = 0xff;

/// A map read or write. Keys are indices of the operation's address parameters.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub struct MapRef {
    pub state: u8,
    pub k0: u8,
    pub k1: u8,
}

#[derive(Clone, Copy, Debug)]
pub enum Expr {
    Lit(U256),
    /// Index of a u256 parameter.
    Param(u8),
    /// Index of a let binding.
    Local(u8),
    /// Index of a scalar state variable.
    Scalar(u8),
    Map(MapRef),
    Add(ExprId, ExprId),
    Sub(ExprId, ExprId),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum CmpOp {
    Le,
    Lt,
    Ge,
    Gt,
    Eq,
    Ne,
}

impl CmpOp {
    pub fn symbol(self) -> &'static str {
        match self {
            CmpOp::Le => "<=",
            CmpOp::Lt => "<",
            CmpOp::Ge => ">=",
            CmpOp::Gt => ">",
            CmpOp::Eq => "==",
            CmpOp::Ne => "!=",
        }
    }

    pub fn negate(self) -> CmpOp {
        match self {
            CmpOp::Le => CmpOp::Gt,
            CmpOp::Lt => CmpOp::Ge,
            CmpOp::Ge => CmpOp::Lt,
            CmpOp::Gt => CmpOp::Le,
            CmpOp::Eq => CmpOp::Ne,
            CmpOp::Ne => CmpOp::Eq,
        }
    }

    pub fn holds<T: Ord>(self, l: T, r: T) -> bool {
        match self {
            CmpOp::Le => l <= r,
            CmpOp::Lt => l < r,
            CmpOp::Ge => l >= r,
            CmpOp::Gt => l > r,
            CmpOp::Eq => l == r,
            CmpOp::Ne => l != r,
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub enum Atom {
    Cmp {
        op: CmpOp,
        l: ExprId,
        r: ExprId,
    },
    /// Comparison of two address parameters.
    Addr {
        eq: bool,
        a: u8,
        b: u8,
    },
}

/// A conjunction of atoms.
pub type Cond = Vec<Atom>;

#[derive(Clone, Copy, Debug)]
pub enum LValue {
    Scalar(u8),
    Map(MapRef),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum AssignOp {
    Set,
    Add,
    Sub,
}

#[derive(Clone, Debug)]
pub struct Stmt {
    pub line: u32,
    /// The statement's source text, for messages.
    pub text: String,
    pub kind: StmtKind,
}

#[derive(Clone, Debug)]
pub enum StmtKind {
    Require { cond: Cond, err: String },
    Let { local: u8, expr: ExprId },
    Assign { target: LValue, op: AssignOp, expr: ExprId },
    If { cond: Cond, then: Vec<Stmt>, else_: Vec<Stmt> },
}

/// A leaf or node of a spec expression (in Program::spec_exprs): an Expr whose
/// ids index the spec arena, read in the pre-state when `old` is set.
#[derive(Clone, Copy, Debug)]
pub struct SpecExpr {
    pub expr: Expr,
    pub old: bool,
}

/// `ensures goal [when guard];`: on every successful run, guard implies goal,
/// read over mathematical integers. Atoms index Program::spec_exprs.
#[derive(Clone, Debug)]
pub struct Ensures {
    pub line: u32,
    pub text: String,
    pub goal: Cond,
    pub guard: Cond,
}

/// A location an operation may write: a scalar, one map entry, or (keys
/// NO_KEY) any entry of a map.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Loc {
    pub state: u8,
    pub k0: u8,
    pub k1: u8,
}

#[derive(Clone, Debug)]
pub struct Op {
    pub name: String,
    pub line: u32,
    pub params: Vec<Param>,
    pub locals: Vec<String>,
    pub body: Vec<Stmt>,
    /// `modifies` clauses: None means no frame is declared.
    pub modifies: Option<Vec<Loc>>,
    pub ensures: Vec<Ensures>,
    /// Line of the first `modifies` clause, for messages.
    pub modifies_line: u32,
}

#[derive(Clone, Debug)]
pub enum InvKind {
    /// A linear condition over scalar state, read as mathematical integers.
    Scalar(Cond),
    /// sum(map) == scalar
    Conserve { map: u8, scalar: u8 },
}

#[derive(Clone, Debug)]
pub struct Invariant {
    pub name: String,
    pub line: u32,
    pub text: String,
    pub kind: InvKind,
}

#[derive(Clone, Debug)]
pub struct Program {
    pub name: String,
    pub states: Vec<State>,
    pub invariants: Vec<Invariant>,
    pub ops: Vec<Op>,
    pub exprs: Vec<Expr>,
    /// Expressions of ensures clauses; interpreters and backends ignore them.
    pub spec_exprs: Vec<SpecExpr>,
}

impl Program {
    pub fn op(&self, name: &str) -> Option<usize> {
        self.ops.iter().position(|o| o.name == name)
    }

    pub fn state(&self, name: &str) -> Option<usize> {
        self.states.iter().position(|s| s.name == name)
    }

    /// Every require's error name, in order of first appearance: the native
    /// code returns error k as k (1-based), 0 for success.
    pub fn errors(&self) -> Vec<String> {
        fn walk(body: &[Stmt], out: &mut Vec<String>) {
            for s in body {
                match &s.kind {
                    StmtKind::Require { err, .. } => {
                        if !out.contains(err) {
                            out.push(err.clone());
                        }
                    }
                    StmtKind::If { then, else_, .. } => {
                        walk(then, out);
                        walk(else_, out);
                    }
                    _ => {}
                }
            }
        }
        let mut out = Vec::new();
        for op in &self.ops {
            walk(&op.body, &mut out);
        }
        out
    }

    /// Render an expression in tl syntax.
    pub fn render(&self, op: Option<&Op>, id: ExprId) -> String {
        match self.exprs[id as usize] {
            Expr::Lit(v) => {
                if v == U256::MAX {
                    "max_u256".into()
                } else if v == U256::MAX_U128 {
                    "max_u128".into()
                } else {
                    v.to_string()
                }
            }
            Expr::Param(p) => op.unwrap().params[p as usize].name.clone(),
            Expr::Local(l) => op.unwrap().locals[l as usize].clone(),
            Expr::Scalar(s) => self.states[s as usize].name.clone(),
            Expr::Map(m) => {
                let op = op.unwrap();
                let mut s = format!("{}[{}]", self.states[m.state as usize].name, op.params[m.k0 as usize].name);
                if m.k1 != NO_KEY {
                    s += &format!("[{}]", op.params[m.k1 as usize].name);
                }
                s
            }
            Expr::Add(l, r) | Expr::Sub(l, r) => {
                let sym = if matches!(self.exprs[id as usize], Expr::Add(..)) { " + " } else { " - " };
                let right = self.render(op, r);
                let right = if matches!(self.exprs[r as usize], Expr::Add(..) | Expr::Sub(..)) {
                    format!("({right})")
                } else {
                    right
                };
                format!("{}{}{}", self.render(op, l), sym, right)
            }
        }
    }
}

impl Program {
    /// The canonical AST dump: one line per node, every index as a number,
    /// each statement's and invariant's source text after " | ". The tl0
    /// parser (src-tl/parse.tl) prints the same format; tests/selfhost_parse.rs
    /// diffs the two.
    pub fn dump(&self) -> String {
        fn atoms(out: &mut String, cond: &[Atom], depth: usize) {
            for a in cond {
                let pad = "  ".repeat(depth);
                match *a {
                    Atom::Cmp { op, l, r } => *out += &format!("{pad}cmp {} {l} {r}\n", op as u8),
                    Atom::Addr { eq, a, b } => *out += &format!("{pad}addr {} {a} {b}\n", eq as u8),
                }
            }
        }
        fn stmts(out: &mut String, body: &[Stmt], depth: usize) {
            let pad = "  ".repeat(depth);
            for s in body {
                match &s.kind {
                    StmtKind::Require { cond, err } => {
                        *out += &format!("{pad}require {} {err} {} | {}\n", s.line, cond.len(), s.text);
                        atoms(out, cond, depth + 1);
                    }
                    StmtKind::Let { local, expr } => {
                        *out += &format!("{pad}let {} {local} {expr} | {}\n", s.line, s.text)
                    }
                    StmtKind::Assign { target, op, expr } => {
                        let t = match target {
                            LValue::Scalar(st) => format!("scalar {st}"),
                            LValue::Map(m) => format!("map {} {} {}", m.state, m.k0, m.k1),
                        };
                        *out += &format!("{pad}assign {} {} {t} {expr} | {}\n", s.line, *op as u8, s.text);
                    }
                    StmtKind::If { cond, then, else_ } => {
                        *out += &format!("{pad}if {} {} | {}\n", s.line, cond.len(), s.text);
                        atoms(out, cond, depth + 1);
                        *out += &format!("{pad}then\n");
                        stmts(out, then, depth + 1);
                        *out += &format!("{pad}else\n");
                        stmts(out, else_, depth + 1);
                        *out += &format!("{pad}end\n");
                    }
                }
            }
        }
        let mut out = format!("ledger {}\n", self.name);
        for s in &self.states {
            out += &format!("state {} {} {}\n", s.name, s.kind.keys(), s.line);
        }
        for i in &self.invariants {
            match &i.kind {
                InvKind::Conserve { map, scalar } => {
                    out += &format!("inv {} {} conserve {map} {scalar} | {}\n", i.name, i.line, i.text)
                }
                InvKind::Scalar(cond) => {
                    out += &format!("inv {} {} scalar {} | {}\n", i.name, i.line, cond.len(), i.text);
                    atoms(&mut out, cond, 1);
                }
            }
        }
        for op in &self.ops {
            out += &format!("op {} {} {} {}\n", op.name, op.line, op.params.len(), op.locals.len());
            for p in &op.params {
                out += &format!("  param {} {}\n", p.name, p.ty as u8);
            }
            for l in &op.locals {
                out += &format!("  local {l}\n");
            }
            stmts(&mut out, &op.body, 1);
        }
        for (id, e) in self.exprs.iter().enumerate() {
            out += &format!("expr {id} ");
            out += &match *e {
                Expr::Lit(v) => format!("lit {} {} {} {}", v.0[3], v.0[2], v.0[1], v.0[0]),
                Expr::Param(p) => format!("param {p}"),
                Expr::Local(l) => format!("local {l}"),
                Expr::Scalar(s) => format!("scalar {s}"),
                Expr::Map(m) => format!("map {} {} {}", m.state, m.k0, m.k1),
                Expr::Add(l, r) => format!("add {l} {r}"),
                Expr::Sub(l, r) => format!("sub {l} {r}"),
            };
            out.push('\n');
        }
        out
    }
}

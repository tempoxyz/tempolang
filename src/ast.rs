//! tl-ledger abstract syntax. Every program is a finite set of operations,
//! each a finite tree of statements: no loops, no recursion, no calls, so every
//! operation is total and runs a bounded number of steps by construction.

use crate::num::U256;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Ty {
    Address,
    U256,
    /// A u256 known to be at most 2^64 - 1 (an ABI uint64, such as a TIP-403
    /// policy id): a number, and a map key.
    U64,
    /// An opaque 32-byte word (a role id): only a map key, a map value, or
    /// copied whole; never arithmetic.
    Bytes32,
}

impl Ty {
    pub fn name(self) -> &'static str {
        match self {
            Ty::Address => "address",
            Ty::U256 => "u256",
            Ty::U64 => "u64",
            Ty::Bytes32 => "bytes32",
        }
    }

    /// Whether values of this type may key a map.
    pub fn is_key(self) -> bool {
        !matches!(self, Ty::U256)
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum StateKind {
    Scalar,
    /// map[k0] v
    Map1,
    /// map[k0][k1] v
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
    /// A bool cell: always 0 (false) or 1 (true). The parser only lets
    /// `true` and `false` be assigned and bools never enter arithmetic.
    pub boolean: bool,
    /// Read-only environment input (`extern`): no operation may write it.
    /// It projects facts owned outside this ledger, such as another
    /// precompile's verdict, as they stand when the operation runs.
    pub ext: bool,
    /// Key types, for maps (Ty::U256 where there is no key).
    pub keys: [Ty; 2],
    /// A bytes32 cell: written only with a bytes32 parameter, constant or
    /// cell, read only as a map key or copied whole.
    pub bytes32: bool,
    /// An address scalar (such as a staged quote token): opaque like a
    /// bytes32 cell, written only with an address parameter, constant or
    /// address cell, read only by copying it whole.
    pub addr: bool,
}

impl State {
    /// The type of an opaque cell's value (bytes32 or address), or None for
    /// a u256 or bool cell.
    pub fn opaque(&self) -> Option<Ty> {
        if self.bytes32 {
            Some(Ty::Bytes32)
        } else if self.addr {
            Some(Ty::Address)
        } else {
            None
        }
    }
}

/// A named constant: `const NAME: bytes32 = 0x...;` (or u64, u256, address).
#[derive(Clone, Debug)]
pub struct Const {
    pub name: String,
    pub ty: Ty,
    pub value: U256,
    pub line: u32,
}

#[derive(Clone, Debug)]
pub struct Param {
    pub name: String,
    pub ty: Ty,
}

pub type ExprId = u32;

/// One key of a map access: a fixed-size, plain value.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum KeyRef {
    /// No key (the second key of a map[k0] v).
    None,
    /// Index of a key-typed parameter.
    Param(u8),
    /// Index of a constant.
    Const(u8),
    /// A state cell read as a key: `state[param]` of a map[k] bytes32, such as
    /// role_admins[role]. It is read at its pre-state value: the checker
    /// rejects a key read after a write to its state on the same path.
    Cell { state: u8, key: u8 },
}

/// The canonical dump of a key (Program::dump): a parameter index as a
/// number, None as 255 (parse.tl's NO_KEY); constants and cell keys, which
/// the tl0 parser does not have yet, as c<i> and cell<state>.<key>.
impl std::fmt::Display for KeyRef {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match *self {
            KeyRef::None => write!(f, "255"),
            KeyRef::Param(p) => write!(f, "{p}"),
            KeyRef::Const(c) => write!(f, "c{c}"),
            KeyRef::Cell { state, key } => write!(f, "cell{state}.{key}"),
        }
    }
}

/// A map read or write.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub struct MapRef {
    pub state: u8,
    pub k0: KeyRef,
    pub k1: KeyRef,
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
    /// sum(m): every entry of a u256 map added up, read as an integer. Only
    /// in invariants.
    Sum(u8),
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
/// KeyRef::None) any entry of a map.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Loc {
    pub state: u8,
    pub k0: KeyRef,
    pub k1: KeyRef,
}

/// A program-wide authorization rule: every write to one of `states` must
/// happen on a path whose checks imply the condition. The condition may name
/// parameters (such as `sender`, the caller); each operation that writes a
/// guarded state gets its own instance, resolved against its parameters.
#[derive(Clone, Debug)]
pub struct Guard {
    pub name: String,
    pub line: u32,
    pub text: String,
    pub states: Vec<u8>,
}

/// A guard resolved against one operation's parameters.
#[derive(Clone, Debug)]
pub struct OpGuard {
    pub guard: u8,
    pub cond: Cond,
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
    /// The guards whose states this operation writes.
    pub guards: Vec<OpGuard>,
    /// Constants and state cells this operation (or a guard instance of it)
    /// uses as map keys, each once: with its key-typed parameters, these are
    /// the terms whose equalities the checker's alias cases enumerate.
    pub terms: Vec<KeyRef>,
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
    pub consts: Vec<Const>,
    pub invariants: Vec<Invariant>,
    pub guards: Vec<Guard>,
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

    /// The type of a key term.
    pub fn key_ty(&self, op: &Op, k: KeyRef) -> Ty {
        match k {
            KeyRef::None => Ty::U256,
            KeyRef::Param(p) => op.params[p as usize].ty,
            KeyRef::Const(c) => self.consts[c as usize].ty,
            KeyRef::Cell { state, .. } => {
                if self.states[state as usize].addr {
                    Ty::Address
                } else {
                    Ty::Bytes32
                }
            }
        }
    }

    /// Render a key in tl syntax (without brackets).
    pub fn key_text(&self, op: &Op, k: KeyRef) -> String {
        match k {
            KeyRef::None => String::new(),
            KeyRef::Param(p) => op.params[p as usize].name.clone(),
            KeyRef::Const(c) => self.consts[c as usize].name.clone(),
            KeyRef::Cell { state, key } => {
                format!("{}[{}]", self.states[state as usize].name, op.params[key as usize].name)
            }
        }
    }

    /// Render a map access in tl syntax.
    pub fn map_text(&self, op: &Op, m: MapRef) -> String {
        let mut s = format!("{}[{}]", self.states[m.state as usize].name, self.key_text(op, m.k0));
        if m.k1 != KeyRef::None {
            s += &format!("[{}]", self.key_text(op, m.k1));
        }
        s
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
            Expr::Map(m) => self.map_text(op.unwrap(), m),
            Expr::Sum(m) => format!("sum({})", self.states[m as usize].name),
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
                Expr::Sum(m) => format!("sum {m}"),
            };
            out.push('\n');
        }
        out
    }
}

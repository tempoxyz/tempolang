//! The tl-ledger checker. It rejects a program unless, for every operation,
//! every alias case of its address parameters and every path:
//!
//! - every subtraction provably stays >= 0 and every addition provably stays
//!   <= max_u256, given the path's requires and branch conditions, the
//!   declared invariants on the pre-state, and the bounds the conservation
//!   invariants imply (distinct entries of a summed map add up to at most the
//!   scalar, because entries are non-negative);
//! - every invariant holds on the post-state: linear scalar invariants are
//!   proved from the same facts, and for sum(m) == s the symbolic change of
//!   sum(m) over the touched entries must equal the change of s;
//! - no require follows a state write, so a revert never leaves partial
//!   writes (atomic by construction);
//! - every invariant holds in the all-zero genesis state.
//!
//! Alias cases are the set partitions of the operation's address parameters:
//! in each, parameters in one class are the same address and parameters in
//! different classes are different addresses, so map entries are exactly
//! identified. Proofs go through prover.rs, which is sound and gives up
//! (rejects) rather than guess.

use crate::ast::*;
use crate::diag::{Diag, Kind};
use crate::num::{I512, U256};
use crate::parse::{MAX_LOCALS, MAX_PARAMS, MAX_STATES};
use crate::prover::{self, Lin, MAX_VARS, Overflow};

pub const MAX_FACTS: usize = 64;
pub const MAX_ENTRIES: usize = 16;
pub const MAX_PATH: usize = 16;
const MAX_CMPS: usize = 8;
/// At most this many != splits in one ensures proof (2^n cases).
pub const MAX_SPLITS: usize = 6;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum AtomKind {
    Param(u8),
    Scalar(u8),
    Map(Key),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct Key {
    state: u8,
    k0: u8,
    k1: u8,
}

#[derive(Clone, Copy)]
struct Entry {
    key: Key,
    atom: u8,
    value: Lin,
}

#[derive(Clone)]
struct Ctx<'a> {
    atoms: Vec<AtomKind>,
    facts: Vec<Lin>,
    param_atom: [Option<u8>; MAX_PARAMS],
    scalar_atom: [u8; MAX_STATES],
    scalars: [Lin; MAX_STATES],
    entries: Vec<Entry>,
    locals: [Lin; MAX_LOCALS],
    effected: bool,
    path: Vec<(&'a Stmt, bool)>,
    /// l != r assumptions on this path: not linear, so overflow and invariant
    /// proofs ignore them; ensures proofs split each into l < r or l > r.
    nes: Vec<(Lin, Lin)>,
}

impl Ctx<'_> {
    fn new() -> Self {
        Ctx {
            atoms: Vec::new(),
            facts: Vec::new(),
            param_atom: [None; MAX_PARAMS],
            scalar_atom: [0; MAX_STATES],
            scalars: [Lin::default(); MAX_STATES],
            entries: Vec::new(),
            locals: [Lin::default(); MAX_LOCALS],
            effected: false,
            path: Vec::new(),
            nes: Vec::new(),
        }
    }
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq)]
pub struct Stats {
    pub ops: usize,
    pub alias_cases: usize,
    pub paths: usize,
    pub obligations: usize,
}

#[derive(Clone, Debug)]
pub struct CheckResult {
    pub diags: Vec<Diag>,
    pub stats: Stats,
}

impl CheckResult {
    pub fn ok(&self) -> bool {
        self.diags.is_empty()
    }
}

/// The current operation was rejected; its diagnostic is recorded.
struct Rejected;

type R<T> = Result<T, Rejected>;

#[derive(Clone, Copy)]
struct CmpEval {
    op: CmpOp,
    l: Lin,
    r: Lin,
}

struct CondEval {
    static_false: bool,
    cmps: Vec<CmpEval>,
}

fn max_u256() -> Lin {
    Lin::constant(I512::from_u256(U256::MAX))
}

/// Check a parsed program: at most one diagnostic per operation (the first
/// failure found), plus genesis failures.
pub fn check(prog: &Program) -> CheckResult {
    let mut c = Checker {
        prog,
        op: None,
        rep: [0; MAX_PARAMS],
        aliasing: String::new(),
        line: 0,
        diags: Vec::new(),
        stats: Stats::default(),
    };
    c.check_genesis();
    for op in &prog.ops {
        c.stats.ops += 1;
        let _ = c.check_op(op);
    }
    CheckResult { diags: c.diags, stats: c.stats }
}

struct Checker<'a> {
    prog: &'a Program,
    op: Option<&'a Op>,
    rep: [u8; MAX_PARAMS],
    aliasing: String,
    line: u32,
    diags: Vec<Diag>,
    stats: Stats,
}

impl<'a> Checker<'a> {
    fn op(&self) -> &'a Op {
        self.op.expect("an operation is being checked")
    }

    fn fail(&mut self, ctx: Option<&Ctx<'a>>, kind: Kind, invariant: &str, message: String) -> Rejected {
        let path = ctx.map(path_text).unwrap_or_default();
        self.diags.push(Diag {
            kind,
            line: self.line,
            op: self.op().name.clone(),
            invariant: invariant.to_string(),
            aliasing: self.aliasing.clone(),
            path,
            message,
        });
        Rejected
    }

    fn limit(&mut self, ctx: &Ctx<'a>, what: &str) -> Rejected {
        let msg = format!("op `{}`: {} exceeds the v0 checker's bounds", self.op().name, what);
        self.fail(Some(ctx), Kind::Limit, "", msg)
    }

    fn lin(&mut self, ctx: &Ctx<'a>, r: Result<Lin, Overflow>) -> R<Lin> {
        r.map_err(|_| self.limit(ctx, "a coefficient"))
    }

    // --- genesis -------------------------------------------------------------------

    fn check_genesis(&mut self) {
        for inv in &self.prog.invariants {
            let InvKind::Scalar(cond) = &inv.kind else {
                continue; // An empty map sums to 0, as does a zero scalar.
            };
            for a in cond {
                let Atom::Cmp { op, l, r } = *a else { continue };
                let holds = match (eval_const(self.prog, l), eval_const(self.prog, r)) {
                    (Some(l), Some(r)) => op.holds(l, r),
                    _ => false,
                };
                if !holds {
                    self.diags.push(Diag {
                        kind: Kind::Genesis,
                        line: inv.line,
                        op: String::new(),
                        invariant: inv.name.clone(),
                        aliasing: String::new(),
                        path: String::new(),
                        message: format!(
                            "invariant `{}` ({}) does not hold in the all-zero genesis state",
                            inv.name, inv.text
                        ),
                    });
                }
            }
        }
    }

    // --- operations ----------------------------------------------------------------

    fn check_op(&mut self, op: &'a Op) -> R<()> {
        self.op = Some(op);
        self.line = op.line;
        self.aliasing.clear();
        let mut addr = Vec::new();
        for (i, p) in op.params.iter().enumerate() {
            self.rep[i] = i as u8;
            if p.ty == Ty::Address {
                addr.push(i as u8);
            }
        }
        let mut classes = vec![0u8; addr.len()];
        self.partitions(&addr, &mut classes, 0, 0)
    }

    /// Enumerate set partitions as restricted growth strings.
    fn partitions(&mut self, addr: &[u8], classes: &mut [u8], i: usize, used: u8) -> R<()> {
        if i == addr.len() {
            for (j, &a) in addr.iter().enumerate() {
                let first = (0..j).find(|&k| classes[k] == classes[j]).unwrap_or(j);
                self.rep[a as usize] = addr[first];
            }
            self.aliasing = self.alias_text(addr, classes);
            self.stats.alias_cases += 1;
            return self.run_case();
        }
        // Newest class first, so the all-distinct case is checked first.
        for g in (0..=used).rev() {
            classes[i] = g;
            self.partitions(addr, classes, i + 1, if g == used { used + 1 } else { used })?;
        }
        Ok(())
    }

    /// "from != to", "from == to", "spender == to != from" (classes joined
    /// by !=, pairwise when there are more than two).
    fn alias_text(&self, addr: &[u8], classes: &[u8]) -> String {
        if addr.len() < 2 {
            return String::new();
        }
        let n_classes = classes.iter().map(|g| g + 1).max().unwrap_or(0);
        let mut out = String::new();
        for g in 0..n_classes {
            if g > 0 {
                out += " != ";
            }
            let names: Vec<&str> = addr
                .iter()
                .zip(classes)
                .filter(|(_, c)| **c == g)
                .map(|(a, _)| self.op().params[*a as usize].name.as_str())
                .collect();
            out += &names.join(" == ");
        }
        if n_classes > 2 {
            out += " (pairwise)";
        }
        out
    }

    fn run_case(&mut self) -> R<()> {
        let mut ctx = Ctx::new();
        // Pre-state scalars and the scalar invariants over them.
        for (i, st) in self.prog.states.iter().enumerate() {
            if st.kind != StateKind::Scalar {
                continue;
            }
            let a = self.new_atom(&mut ctx, AtomKind::Scalar(i as u8))?;
            ctx.scalar_atom[i] = a;
            ctx.scalars[i] = Lin::variable(a as usize);
        }
        for inv in &self.prog.invariants {
            let InvKind::Scalar(cond) = &inv.kind else { continue };
            for a in cond {
                let Atom::Cmp { op, l, r } = *a else { continue };
                let l = self.eval_pure(&ctx, l)?;
                let r = self.eval_pure(&ctx, r)?;
                self.assume_cmp(&mut ctx, CmpEval { op, l, r })?;
            }
        }
        let body: &'a [Stmt] = &self.op().body;
        self.exec_seq(&mut ctx, &[body])
    }

    fn new_atom(&mut self, ctx: &mut Ctx<'a>, kind: AtomKind) -> R<u8> {
        if ctx.atoms.len() >= MAX_VARS {
            return Err(self.limit(ctx, "the number of symbolic values"));
        }
        let a = ctx.atoms.len();
        ctx.atoms.push(kind);
        // Every value is a u256.
        self.add_fact(ctx, Lin::variable(a))?;
        let hi = self.lin(ctx, max_u256().sub(&Lin::variable(a)))?;
        self.add_fact(ctx, hi)?;
        Ok(a as u8)
    }

    fn add_fact(&mut self, ctx: &mut Ctx<'a>, f: Lin) -> R<()> {
        if ctx.facts.len() >= MAX_FACTS {
            return Err(self.limit(ctx, "the number of facts on a path"));
        }
        ctx.facts.push(f);
        Ok(())
    }

    fn assume_cmp(&mut self, ctx: &mut Ctx<'a>, e: CmpEval) -> R<()> {
        let d_rl = self.lin(ctx, e.r.sub(&e.l))?;
        let d_lr = self.lin(ctx, e.l.sub(&e.r))?;
        match e.op {
            CmpOp::Le => self.add_fact(ctx, d_rl),
            CmpOp::Lt => {
                let f = self.lin(ctx, d_rl.add_const(-1))?;
                self.add_fact(ctx, f)
            }
            CmpOp::Ge => self.add_fact(ctx, d_lr),
            CmpOp::Gt => {
                let f = self.lin(ctx, d_lr.add_const(-1))?;
                self.add_fact(ctx, f)
            }
            CmpOp::Eq => {
                self.add_fact(ctx, d_rl)?;
                self.add_fact(ctx, d_lr)
            }
            CmpOp::Ne => {
                // Not linear: assume nothing here (sound); ensures proofs split it.
                ctx.nes.push((e.l, e.r));
                Ok(())
            }
        }
    }

    /// Prove goal >= 0 on this path.
    fn prove(&mut self, ctx: &Ctx<'a>, goal: &Lin) -> bool {
        self.stats.obligations += 1;
        if goal.is_constant() {
            return !goal.c.is_neg();
        }
        self.prove_with(ctx, &[], goal)
    }

    /// Prove goal >= 0 from the path's facts plus extra facts. A constant
    /// negative goal still succeeds when the facts are contradictory.
    fn prove_with(&mut self, ctx: &Ctx<'a>, extra: &[Lin], goal: &Lin) -> bool {
        if goal.is_constant() && !goal.c.is_neg() {
            return true;
        }
        let mut rows = ctx.facts.clone();
        rows.extend_from_slice(extra);
        // Conservation bounds: distinct entries of a summed map add up to at
        // most the scalar's pre-state value (entries are non-negative).
        for inv in &self.prog.invariants {
            let InvKind::Conserve { map, scalar } = inv.kind else { continue };
            let mut row = Lin::variable(ctx.scalar_atom[scalar as usize] as usize);
            let mut ok = true;
            for e in &ctx.entries {
                if e.key.state == map {
                    match row.a[e.atom as usize].checked_sub(I512::from_i64(1)) {
                        Some(v) => row.a[e.atom as usize] = v,
                        None => ok = false,
                    }
                }
            }
            if ok {
                rows.push(row);
            }
        }
        prover::prove_nonneg(&rows, goal)
    }

    fn entry(&mut self, ctx: &mut Ctx<'a>, m: MapRef) -> R<usize> {
        let key = Key {
            state: m.state,
            k0: self.rep[m.k0 as usize],
            k1: if m.k1 == NO_KEY { NO_KEY } else { self.rep[m.k1 as usize] },
        };
        if let Some(i) = ctx.entries.iter().position(|e| e.key == key) {
            return Ok(i);
        }
        if ctx.entries.len() >= MAX_ENTRIES {
            return Err(self.limit(ctx, "the number of map entries"));
        }
        let a = self.new_atom(ctx, AtomKind::Map(key))?;
        ctx.entries.push(Entry { key, atom: a, value: Lin::variable(a as usize) });
        Ok(ctx.entries.len() - 1)
    }

    // --- execution -----------------------------------------------------------------

    fn exec_seq(&mut self, ctx: &mut Ctx<'a>, conts: &[&'a [Stmt]]) -> R<()> {
        for (k, seq) in conts.iter().enumerate() {
            for (i, stmt) in seq.iter().enumerate() {
                self.line = stmt.line;
                match &stmt.kind {
                    StmtKind::Require { cond, .. } => {
                        if ctx.effected {
                            let msg = format!(
                                "op `{}`: `{}` follows a state write; every check must come before the first write so a revert leaves no partial writes",
                                self.op().name,
                                stmt.text
                            );
                            return Err(self.fail(Some(ctx), Kind::RequireAfterEffect, "", msg));
                        }
                        let ev = self.eval_cond(ctx, cond, stmt)?;
                        if ev.static_false {
                            return Ok(()); // This path always reverts.
                        }
                        for e in ev.cmps {
                            self.assume_cmp(ctx, e)?;
                        }
                    }
                    StmtKind::Let { local, expr } => {
                        ctx.locals[*local as usize] = self.eval(ctx, *expr, stmt)?;
                    }
                    StmtKind::Assign { target, op, expr } => self.exec_assign(ctx, stmt, *target, *op, *expr)?,
                    StmtKind::If { cond, then, else_ } => {
                        let ev = self.eval_cond(ctx, cond, stmt)?;
                        let rest: &'a [Stmt] = &seq[i + 1..];
                        let later = &conts[k + 1..];
                        // Then branch.
                        if !ev.static_false {
                            let mut t = self.fork(ctx, stmt, true)?;
                            for e in &ev.cmps {
                                self.assume_cmp(&mut t, *e)?;
                            }
                            self.exec_seq(&mut t, &join(then, rest, later))?;
                        }
                        // Else branch: assume the negation when it is linear.
                        let statically_true = !ev.static_false && ev.cmps.is_empty();
                        if !statically_true {
                            let mut f = self.fork(ctx, stmt, false)?;
                            if !ev.static_false && ev.cmps.len() == 1 {
                                let mut neg = ev.cmps[0];
                                neg.op = neg.op.negate();
                                self.assume_cmp(&mut f, neg)?;
                            }
                            self.exec_seq(&mut f, &join(else_, rest, later))?;
                        }
                        return Ok(());
                    }
                }
            }
        }
        self.stats.paths += 1;
        self.check_invariants(ctx)?;
        self.check_ensures(ctx)?;
        self.check_modifies(ctx)
    }

    fn fork(&mut self, ctx: &Ctx<'a>, stmt: &'a Stmt, taken: bool) -> R<Ctx<'a>> {
        if ctx.path.len() >= MAX_PATH {
            return Err(self.limit(ctx, "the number of branches on a path"));
        }
        let mut n = ctx.clone();
        n.path.push((stmt, taken));
        Ok(n)
    }

    fn exec_assign(&mut self, ctx: &mut Ctx<'a>, stmt: &'a Stmt, target: LValue, aop: AssignOp, expr: ExprId) -> R<()> {
        let rhs = self.eval(ctx, expr, stmt)?;
        let cur = match target {
            LValue::Scalar(s) => ctx.scalars[s as usize],
            LValue::Map(m) => {
                let e = self.entry(ctx, m)?;
                ctx.entries[e].value
            }
        };
        let value = match aop {
            AssignOp::Set => rhs,
            AssignOp::Add => {
                let v = self.lin(ctx, cur.add(&rhs))?;
                let goal = self.lin(ctx, max_u256().sub(&v))?;
                if !self.prove(ctx, &goal) {
                    let msg = format!("op `{}`: cannot prove `{}` does not overflow u256", self.op().name, stmt.text);
                    return Err(self.fail(Some(ctx), Kind::Overflow, "", msg));
                }
                v
            }
            AssignOp::Sub => {
                let v = self.lin(ctx, cur.sub(&rhs))?;
                if !self.prove(ctx, &v) {
                    let msg = format!(
                        "op `{}`: cannot prove `{}` does not underflow (no require implies the amount is at most the current value)",
                        self.op().name,
                        stmt.text
                    );
                    return Err(self.fail(Some(ctx), Kind::Underflow, "", msg));
                }
                v
            }
        };
        match target {
            LValue::Scalar(s) => ctx.scalars[s as usize] = value,
            LValue::Map(m) => {
                let e = self.entry(ctx, m)?;
                ctx.entries[e].value = value;
            }
        }
        ctx.effected = true;
        Ok(())
    }

    /// Conjunctions short-circuit (in the interpreter and the native code),
    /// so atom k runs only when atoms 0..k held: its obligations may assume
    /// them, and atoms after a statically false address atom never run.
    /// Those assumptions are scoped to the condition: they are removed from
    /// the path's facts before returning (the caller assumes what holds on
    /// each branch).
    fn eval_cond(&mut self, ctx: &mut Ctx<'a>, cond: &[Atom], stmt: &'a Stmt) -> R<CondEval> {
        let mut ev = CondEval { static_false: false, cmps: Vec::new() };
        // Start and end of each scoped fact range in ctx.facts.
        let mut scoped: Vec<(usize, usize)> = Vec::new();
        // A != atom is kept aside in ctx.nes rather than as a fact; it is
        // scoped to the condition the same way.
        let nes_len = ctx.nes.len();
        let mut result = Ok(());
        for a in cond {
            match *a {
                Atom::Addr { eq, a, b } => {
                    let same = self.rep[a as usize] == self.rep[b as usize];
                    if same != eq {
                        ev.static_false = true;
                        break;
                    }
                }
                Atom::Cmp { op, l, r } => {
                    if ev.cmps.len() >= MAX_CMPS {
                        result = Err(self.limit(ctx, "a condition"));
                        break;
                    }
                    let l = match self.eval(ctx, l, stmt) {
                        Ok(v) => v,
                        Err(e) => {
                            result = Err(e);
                            break;
                        }
                    };
                    let r = match self.eval(ctx, r, stmt) {
                        Ok(v) => v,
                        Err(e) => {
                            result = Err(e);
                            break;
                        }
                    };
                    let e = CmpEval { op, l, r };
                    ev.cmps.push(e);
                    let start = ctx.facts.len();
                    if let Err(e) = self.assume_cmp(ctx, e) {
                        result = Err(e);
                        break;
                    }
                    scoped.push((start, ctx.facts.len()));
                }
            }
        }
        // Remove the scoped facts, last range first so earlier indices hold.
        let mut i = scoped.len();
        while i > 0 {
            i -= 1;
            let (start, end) = scoped[i];
            ctx.facts.drain(start..end);
        }
        ctx.nes.truncate(nes_len);
        result.map(|_| ev)
    }

    /// Evaluate a u256 expression symbolically, discharging an obligation for
    /// each + and -.
    fn eval(&mut self, ctx: &mut Ctx<'a>, id: ExprId, stmt: &'a Stmt) -> R<Lin> {
        Ok(match self.prog.exprs[id as usize] {
            Expr::Lit(v) => Lin::constant(I512::from_u256(v)),
            Expr::Param(p) => {
                let a = match ctx.param_atom[p as usize] {
                    Some(a) => a,
                    None => {
                        let a = self.new_atom(ctx, AtomKind::Param(p))?;
                        ctx.param_atom[p as usize] = Some(a);
                        a
                    }
                };
                Lin::variable(a as usize)
            }
            Expr::Local(l) => ctx.locals[l as usize],
            Expr::Scalar(s) => ctx.scalars[s as usize],
            Expr::Map(m) => {
                let e = self.entry(ctx, m)?;
                ctx.entries[e].value
            }
            Expr::Add(l, r) => {
                let l = self.eval(ctx, l, stmt)?;
                let r = self.eval(ctx, r, stmt)?;
                let v = self.lin(ctx, l.add(&r))?;
                let goal = self.lin(ctx, max_u256().sub(&v))?;
                if !self.prove(ctx, &goal) {
                    let msg = format!(
                        "op `{}`: cannot prove `{}` does not overflow u256 in `{}`",
                        self.op().name,
                        self.prog.render(Some(self.op()), id),
                        stmt.text
                    );
                    return Err(self.fail(Some(ctx), Kind::Overflow, "", msg));
                }
                v
            }
            Expr::Sub(l, r) => {
                let l = self.eval(ctx, l, stmt)?;
                let r = self.eval(ctx, r, stmt)?;
                let v = self.lin(ctx, l.sub(&r))?;
                if !self.prove(ctx, &v) {
                    let msg = format!(
                        "op `{}`: cannot prove `{}` does not underflow in `{}`",
                        self.op().name,
                        self.prog.render(Some(self.op()), id),
                        stmt.text
                    );
                    return Err(self.fail(Some(ctx), Kind::Underflow, "", msg));
                }
                v
            }
        })
    }

    /// Evaluate an invariant expression (scalars and literals) as integers.
    fn eval_pure(&mut self, ctx: &Ctx<'a>, id: ExprId) -> R<Lin> {
        match self.prog.exprs[id as usize] {
            Expr::Lit(v) => Ok(Lin::constant(I512::from_u256(v))),
            Expr::Scalar(s) => Ok(ctx.scalars[s as usize]),
            Expr::Add(l, r) => {
                let (l, r) = (self.eval_pure(ctx, l)?, self.eval_pure(ctx, r)?);
                self.lin(ctx, l.add(&r))
            }
            Expr::Sub(l, r) => {
                let (l, r) = (self.eval_pure(ctx, l)?, self.eval_pure(ctx, r)?);
                self.lin(ctx, l.sub(&r))
            }
            Expr::Param(_) | Expr::Local(_) | Expr::Map(_) => unreachable!("the parser allows none in invariants"),
        }
    }

    fn check_invariants(&mut self, ctx: &mut Ctx<'a>) -> R<()> {
        self.line = self.op().line;
        let prog = self.prog;
        for inv in &prog.invariants {
            match &inv.kind {
                InvKind::Scalar(cond) => {
                    for a in cond {
                        let Atom::Cmp { op, l, r } = *a else { continue };
                        let l = self.eval_pure(ctx, l)?;
                        let r = self.eval_pure(ctx, r)?;
                        let mut post = Ctx::new();
                        self.assume_cmp(&mut post, CmpEval { op, l, r })?;
                        for goal in &post.facts {
                            if !self.prove(ctx, goal) {
                                let msg = format!(
                                    "op `{}` may break invariant `{}` ({})",
                                    self.op().name,
                                    inv.name,
                                    inv.text
                                );
                                return Err(self.fail(Some(ctx), Kind::Invariant, &inv.name, msg));
                            }
                        }
                    }
                }
                InvKind::Conserve { map, scalar } => {
                    let mut dmap = Lin::default();
                    for i in 0..ctx.entries.len() {
                        let e = ctx.entries[i];
                        if e.key.state != *map {
                            continue;
                        }
                        let d = self.lin(ctx, e.value.sub(&Lin::variable(e.atom as usize)))?;
                        dmap = self.lin(ctx, dmap.add(&d))?;
                    }
                    let s = *scalar as usize;
                    let dscalar = self.lin(ctx, ctx.scalars[s].sub(&Lin::variable(ctx.scalar_atom[s] as usize)))?;
                    let diff = self.lin(ctx, dmap.sub(&dscalar))?;
                    let zero = diff.is_constant() && diff.c.is_zero();
                    if !zero {
                        let up = self.prove(ctx, &diff);
                        let neg = self.lin(ctx, diff.scale(I512::from_i64(-1)))?;
                        let down = self.prove(ctx, &neg);
                        if !(up && down) {
                            let msg = format!(
                                "op `{}` breaks invariant `{}` ({}): sum({}) changes by {} but {} changes by {}",
                                self.op().name,
                                inv.name,
                                inv.text,
                                prog.states[*map as usize].name,
                                self.render_lin(ctx, &dmap),
                                prog.states[s].name,
                                self.render_lin(ctx, &dscalar),
                            );
                            return Err(self.fail(Some(ctx), Kind::Conservation, &inv.name, msg));
                        }
                    }
                }
            }
        }
        Ok(())
    }

    // --- two-state specs (docs/SPECS.md) ------------------------------------------

    /// Every location the op's modifies clauses leave out is unchanged on
    /// this success path.
    fn check_modifies(&mut self, ctx: &mut Ctx<'a>) -> R<()> {
        let op = self.op();
        let Some(locs) = &op.modifies else { return Ok(()) };
        self.line = op.modifies_line;
        let covered = |rep: &[u8; MAX_PARAMS], state: u8, k0: u8, k1: u8| {
            let norm = |k: u8| if k == NO_KEY { NO_KEY } else { rep[k as usize] };
            locs.iter().any(|l| l.state == state && (l.k0 == NO_KEY || (norm(l.k0) == k0 && norm(l.k1) == k1)))
        };
        let mut changed = Vec::new();
        for (i, st) in self.prog.states.iter().enumerate() {
            if st.kind == StateKind::Scalar && !covered(&self.rep, i as u8, NO_KEY, NO_KEY) {
                changed.push((ctx.scalars[i], Lin::variable(ctx.scalar_atom[i] as usize), AtomKind::Scalar(i as u8)));
            }
        }
        for e in &ctx.entries {
            if !covered(&self.rep, e.key.state, e.key.k0, e.key.k1) {
                changed.push((e.value, Lin::variable(e.atom as usize), AtomKind::Map(e.key)));
            }
        }
        for (post, pre, kind) in changed {
            let d = self.lin(ctx, post.sub(&pre))?;
            let neg = self.lin(ctx, d.scale(I512::from_i64(-1)))?;
            let zero = d.is_constant() && d.c.is_zero();
            if !zero && !(self.prove(ctx, &d) && self.prove(ctx, &neg)) {
                let msg = format!(
                    "op `{}` may change `{}`, which its modifies clauses leave out",
                    op.name,
                    self.atom_name(kind)
                );
                return Err(self.fail(Some(ctx), Kind::Modifies, "", msg));
            }
        }
        Ok(())
    }

    /// Every ensures clause holds on this success path.
    fn check_ensures(&mut self, ctx: &mut Ctx<'a>) -> R<()> {
        let op = self.op();
        for ens in &op.ensures {
            self.line = ens.line;
            // Guard: address atoms decide statically per alias case; != atoms
            // join the path's != splits; the rest become facts.
            let mut vacuous = false;
            let mut extra: Vec<Lin> = Vec::new();
            let mut splits = ctx.nes.clone();
            for a in &ens.guard {
                match *a {
                    Atom::Addr { eq, a, b } => vacuous |= (self.rep[a as usize] == self.rep[b as usize]) != eq,
                    Atom::Cmp { op: CmpOp::Ne, l, r } => {
                        let (l, r) = (self.eval_spec(ctx, l)?, self.eval_spec(ctx, r)?);
                        splits.push((l, r));
                    }
                    Atom::Cmp { op, l, r } => {
                        let (l, r) = (self.eval_spec(ctx, l)?, self.eval_spec(ctx, r)?);
                        let mut tmp = Ctx::new();
                        self.assume_cmp(&mut tmp, CmpEval { op, l, r })?;
                        extra.extend(tmp.facts);
                    }
                }
            }
            if vacuous {
                continue;
            }
            // Goal: each atom as a disjunction of conjunctions of goals >= 0.
            let mut goals: Vec<Vec<Vec<Lin>>> = Vec::new();
            for a in &ens.goal {
                match *a {
                    Atom::Addr { eq, a, b } => {
                        let holds = (self.rep[a as usize] == self.rep[b as usize]) == eq;
                        goals.push(vec![vec![Lin::constant(I512::from_i64(if holds { 0 } else { -1 }))]]);
                    }
                    Atom::Cmp { op: CmpOp::Ne, l, r } => {
                        let (l, r) = (self.eval_spec(ctx, l)?, self.eval_spec(ctx, r)?);
                        let lt = self.lin(ctx, r.sub(&l).and_then(|d| d.add_const(-1)))?;
                        let gt = self.lin(ctx, l.sub(&r).and_then(|d| d.add_const(-1)))?;
                        goals.push(vec![vec![lt], vec![gt]]);
                    }
                    Atom::Cmp { op, l, r } => {
                        let (l, r) = (self.eval_spec(ctx, l)?, self.eval_spec(ctx, r)?);
                        let mut tmp = Ctx::new();
                        self.assume_cmp(&mut tmp, CmpEval { op, l, r })?;
                        goals.push(vec![tmp.facts]);
                    }
                }
            }
            if splits.len() > MAX_SPLITS {
                return Err(self.limit(ctx, "the number of != conditions in an ensures proof"));
            }
            for mask in 0u32..(1 << splits.len()) {
                let mut case = extra.clone();
                for (i, (l, r)) in splits.iter().enumerate() {
                    // Bit set: l > r, else l < r.
                    let f = if mask >> i & 1 == 1 { l.sub(r) } else { r.sub(l) };
                    let f = self.lin(ctx, f.and_then(|d| d.add_const(-1)))?;
                    case.push(f);
                }
                if prover::infeasible(&[ctx.facts.as_slice(), case.as_slice()].concat()) {
                    continue; // This case cannot happen on this path.
                }
                for alts in &goals {
                    let mut ok = false;
                    for conj in alts {
                        let mut all = true;
                        for g in conj {
                            self.stats.obligations += 1;
                            if !self.prove_with(ctx, &case, g) {
                                all = false;
                                break;
                            }
                        }
                        if all {
                            ok = true;
                            break;
                        }
                    }
                    if !ok {
                        let msg = format!("op `{}` may not ensure `{}`", op.name, ens.text);
                        return Err(self.fail(Some(ctx), Kind::Ensures, "", msg));
                    }
                }
            }
        }
        Ok(())
    }

    /// Evaluate a spec expression as an integer: old(...) leaves read the
    /// pre-state atoms, the rest the path's post-state values.
    fn eval_spec(&mut self, ctx: &mut Ctx<'a>, id: ExprId) -> R<Lin> {
        let SpecExpr { expr, old } = self.prog.spec_exprs[id as usize];
        Ok(match expr {
            Expr::Lit(v) => Lin::constant(I512::from_u256(v)),
            Expr::Param(p) => {
                let a = match ctx.param_atom[p as usize] {
                    Some(a) => a,
                    None => {
                        let a = self.new_atom(ctx, AtomKind::Param(p))?;
                        ctx.param_atom[p as usize] = Some(a);
                        a
                    }
                };
                Lin::variable(a as usize)
            }
            Expr::Scalar(s) => {
                if old {
                    Lin::variable(ctx.scalar_atom[s as usize] as usize)
                } else {
                    ctx.scalars[s as usize]
                }
            }
            Expr::Map(m) => {
                let e = self.entry(ctx, m)?;
                if old { Lin::variable(ctx.entries[e].atom as usize) } else { ctx.entries[e].value }
            }
            Expr::Add(l, r) => {
                let (l, r) = (self.eval_spec(ctx, l)?, self.eval_spec(ctx, r)?);
                self.lin(ctx, l.add(&r))?
            }
            Expr::Sub(l, r) => {
                let (l, r) = (self.eval_spec(ctx, l)?, self.eval_spec(ctx, r)?);
                self.lin(ctx, l.sub(&r))?
            }
            Expr::Local(_) => unreachable!("ensures clauses come before any let"),
        })
    }

    // --- rendering for messages ----------------------------------------------------

    fn atom_name(&self, kind: AtomKind) -> String {
        let op = self.op();
        match kind {
            AtomKind::Param(p) => op.params[p as usize].name.clone(),
            AtomKind::Scalar(s) => self.prog.states[s as usize].name.clone(),
            AtomKind::Map(k) => {
                let st = &self.prog.states[k.state as usize].name;
                if k.k1 == NO_KEY {
                    format!("{}[{}]", st, op.params[k.k0 as usize].name)
                } else {
                    format!("{}[{}][{}]", st, op.params[k.k0 as usize].name, op.params[k.k1 as usize].name)
                }
            }
        }
    }

    fn render_lin(&self, ctx: &Ctx<'a>, l: &Lin) -> String {
        let one = I512::from_i64(1);
        let mut out = String::new();
        for (i, kind) in ctx.atoms.iter().enumerate() {
            let k = l.a[i];
            if k.is_zero() {
                continue;
            }
            if out.is_empty() {
                if k.is_neg() {
                    out += "-";
                }
            } else {
                out += if k.is_neg() { " - " } else { " + " };
            }
            let abs = abs(k);
            if abs != one {
                out += &format!("{abs}*");
            }
            out += &self.atom_name(*kind);
        }
        if out.is_empty() {
            out = l.c.to_string();
        } else if !l.c.is_zero() {
            out += &format!(" {} {}", if l.c.is_neg() { "-" } else { "+" }, abs(l.c));
        }
        out
    }
}

fn abs(v: I512) -> I512 {
    if v.is_neg() { v.checked_neg().unwrap_or(v) } else { v }
}

fn join<'a>(a: &'a [Stmt], b: &'a [Stmt], later: &[&'a [Stmt]]) -> Vec<&'a [Stmt]> {
    let mut out = Vec::with_capacity(2 + later.len());
    out.push(a);
    out.push(b);
    out.extend_from_slice(later);
    out
}

fn path_text(ctx: &Ctx<'_>) -> String {
    ctx.path
        .iter()
        .map(|(stmt, taken)| format!("{} -> {}", stmt.text, if *taken { "then" } else { "else" }))
        .collect::<Vec<_>>()
        .join("; ")
}

/// An invariant expression in the all-zero state, as an integer.
fn eval_const(prog: &Program, id: ExprId) -> Option<I512> {
    match prog.exprs[id as usize] {
        Expr::Lit(v) => Some(I512::from_u256(v)),
        Expr::Scalar(_) => Some(I512::ZERO),
        Expr::Add(l, r) => eval_const(prog, l)?.checked_add(eval_const(prog, r)?),
        Expr::Sub(l, r) => eval_const(prog, l)?.checked_sub(eval_const(prog, r)?),
        Expr::Param(_) | Expr::Local(_) | Expr::Map(_) => unreachable!("the parser allows none in invariants"),
    }
}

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
//! - every invariant holds in the all-zero genesis state;
//! - every write to a guarded state happens on a path whose checks imply the
//!   guard's condition (authorization paths: a guard such as
//!   `guard unpaused: !paused before balance` makes a forgotten pause check
//!   a compile error, not a review comment).
//!
//! Bool cells are 0 or 1: the parser admits only `true`/`false` writes, and
//! an extern (environment input) must be supplied as 0 or 1 by its caller.
//!
//! Alias cases are the set partitions of the operation's key terms (its
//! address, u64 and bytes32 parameters, and the constants and state cells it
//! uses as map keys), each class holding terms of one type: in each case,
//! terms in one class are equal and terms in different classes differ, so
//! map entries are exactly identified. Two constants of different values
//! never share a class. A state cell used as a key (role_admins[role]) is a
//! term read at its pre-state value; a key read after a write to its state on
//! the same path is rejected, so that reading stays exact. Proofs go through prover.rs, which is sound and gives up
//! (rejects) rather than guess.

use crate::ast::*;
use crate::diag::{Diag, Kind};
use crate::num::{I512, U256};
use crate::parse::{MAX_LOCALS, MAX_PARAMS, MAX_STATES, MAX_TERMS};
use crate::prover::{self, Lin, MAX_VARS, Overflow};

pub const MAX_FACTS: usize = 128;
pub const MAX_ENTRIES: usize = 32;
pub const MAX_PATH: usize = 16;
const MAX_CMPS: usize = 8;
/// At most this many != splits in one ensures proof (2^n cases).
pub const MAX_SPLITS: usize = 6;
/// Key terms of one operation: its parameters, then its constant and cell keys.
const N_TERMS: usize = MAX_PARAMS + MAX_TERMS;
/// No key.
const NO_TERM: u8 = 0xff;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum AtomKind {
    Param(u8),
    Scalar(u8),
    Map(Key),
    /// The pre-state value of sum(m), for a map an invariant sums: an
    /// integer >= 0 with no upper bound (u256 entries may add up past
    /// max_u256).
    Sum(u8),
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
    scalars: Vec<Lin>,
    /// The atom of sum(m)'s pre-state value, for each map an invariant sums.
    sum_atom: [Option<u8>; MAX_STATES],
    entries: Vec<Entry>,
    locals: Vec<Lin>,
    effected: bool,
    /// Bit s: state s was written on this path.
    written: u32,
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
            scalars: vec![Lin::default(); MAX_STATES],
            sum_atom: [None; MAX_STATES],
            entries: Vec::new(),
            locals: vec![Lin::default(); MAX_LOCALS],
            effected: false,
            written: 0,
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
        rep: [0; N_TERMS],
        class_val: [None; N_TERMS],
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
    /// Each key term's class representative (its first term).
    rep: [u8; N_TERMS],
    /// The constant value of each representative's class, if it has one.
    class_val: [Option<U256>; N_TERMS],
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
        let msg = format!("op `{}`: {} exceeds the tl checker's bounds", self.op().name, what);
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
        // Key terms: key-typed parameters first (so a class's representative
        // is a parameter whenever it holds one), then constants and cells.
        let mut terms = Vec::new();
        for i in 0..N_TERMS {
            self.rep[i] = i as u8;
            self.class_val[i] = None;
        }
        for (i, p) in op.params.iter().enumerate() {
            if p.ty.is_key() {
                terms.push(KeyTerm { id: i as u8, ty: p.ty, val: None });
            }
        }
        for (i, k) in op.terms.iter().enumerate() {
            let val = match *k {
                KeyRef::Const(c) => Some(self.prog.consts[c as usize].value),
                _ => None,
            };
            terms.push(KeyTerm { id: (MAX_PARAMS + i) as u8, ty: self.prog.key_ty(op, *k), val });
        }
        let mut classes = vec![0u8; terms.len()];
        self.partitions(&terms, &mut classes, 0, 0)
    }

    /// Enumerate set partitions as restricted growth strings, joining only
    /// terms of one type and never two different constants.
    fn partitions(&mut self, terms: &[KeyTerm], classes: &mut [u8], i: usize, used: u8) -> R<()> {
        if i == terms.len() {
            // Equal constants must share a class.
            for a in 0..terms.len() {
                for b in a + 1..terms.len() {
                    if terms[a].val.is_some() && terms[a].val == terms[b].val && classes[a] != classes[b] {
                        return Ok(());
                    }
                }
            }
            for (j, t) in terms.iter().enumerate() {
                let first = (0..j).find(|&k| classes[k] == classes[j]).unwrap_or(j);
                self.rep[t.id as usize] = terms[first].id;
            }
            for t in terms {
                if t.val.is_some() {
                    self.class_val[self.rep[t.id as usize] as usize] = t.val;
                }
            }
            self.aliasing = self.alias_text(terms, classes);
            self.stats.alias_cases += 1;
            let r = self.run_case();
            for t in terms {
                self.class_val[t.id as usize] = None;
            }
            return r;
        }
        // Newest class first, so the all-distinct case is checked first.
        for g in (0..=used).rev() {
            if g < used {
                let first = classes[..i].iter().position(|&c| c == g).expect("class g is in use");
                let clash = terms[i].val.is_some()
                    && (0..i).any(|k| classes[k] == g && terms[k].val.is_some() && terms[k].val != terms[i].val);
                if terms[first].ty != terms[i].ty || clash {
                    continue;
                }
            }
            classes[i] = g;
            self.partitions(terms, classes, i + 1, if g == used { used + 1 } else { used })?;
        }
        Ok(())
    }

    fn term_name(&self, id: u8) -> String {
        let op = self.op();
        if (id as usize) < MAX_PARAMS {
            op.params[id as usize].name.clone()
        } else {
            self.prog.key_text(op, op.terms[id as usize - MAX_PARAMS])
        }
    }

    /// "from != to", "from == to", "spender == to != from" (classes joined
    /// by !=, pairwise when there are more than two), one group per key type
    /// with at least two terms, groups joined by "; ".
    fn alias_text(&self, terms: &[KeyTerm], classes: &[u8]) -> String {
        let mut groups = Vec::new();
        for ty in [Ty::Address, Ty::Bytes32, Ty::U64] {
            let members: Vec<usize> = (0..terms.len()).filter(|&j| terms[j].ty == ty).collect();
            if members.len() < 2 {
                continue;
            }
            let mut seen: Vec<u8> = Vec::new();
            for &j in &members {
                if !seen.contains(&classes[j]) {
                    seen.push(classes[j]);
                }
            }
            let mut out = String::new();
            for (n, g) in seen.iter().enumerate() {
                if n > 0 {
                    out += " != ";
                }
                let names: Vec<String> =
                    members.iter().filter(|&&j| classes[j] == *g).map(|&j| self.term_name(terms[j].id)).collect();
                out += &names.join(" == ");
            }
            if seen.len() > 2 {
                out += " (pairwise)";
            }
            groups.push(out);
        }
        groups.join("; ")
    }

    /// The representative term of a key, or NO_TERM.
    fn key_rep(&self, k: KeyRef) -> u8 {
        let op = self.op();
        let id = match k {
            KeyRef::None => return NO_TERM,
            KeyRef::Param(p) => p as usize,
            _ => MAX_PARAMS + op.terms.iter().position(|t| *t == k).expect("the parser records every key term"),
        };
        self.rep[id]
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
        for m in summed_maps(self.prog) {
            if ctx.atoms.len() >= MAX_VARS {
                return Err(self.limit(&ctx, "the number of symbolic values"));
            }
            let a = ctx.atoms.len();
            ctx.atoms.push(AtomKind::Sum(m));
            self.add_fact(&mut ctx, Lin::variable(a))?;
            ctx.sum_atom[m as usize] = Some(a as u8);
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
        // Every value is a u256; a bool is 0 or 1.
        self.add_fact(ctx, Lin::variable(a))?;
        let state = match kind {
            AtomKind::Param(_) | AtomKind::Sum(_) => None,
            AtomKind::Scalar(s) => Some(s),
            AtomKind::Map(k) => Some(k.state),
        };
        let top = match (kind, state) {
            (_, Some(s)) if self.prog.states[s as usize].boolean => Lin::constant(I512::from_i64(1)),
            (AtomKind::Param(p), _) if self.op().params[p as usize].ty == Ty::U64 => {
                Lin::constant(I512::from_u256(U256::from_u64(u64::MAX)))
            }
            _ => max_u256(),
        };
        let hi = self.lin(ctx, top.sub(&Lin::variable(a)))?;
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
        // Likewise for every map an invariant sums: distinct entries add up
        // to at most sum(m)'s pre-state value.
        for (m, a) in ctx.sum_atom.iter().enumerate() {
            let Some(a) = *a else { continue };
            let mut row = Lin::variable(a as usize);
            let mut ok = true;
            for e in &ctx.entries {
                if e.key.state as usize == m {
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
        for k in [m.k0, m.k1] {
            if let KeyRef::Cell { state, .. } = k
                && ctx.written & (1 << state) != 0
            {
                let msg = format!(
                    "op `{}`: key `{}` is read after a write to `{}` on this path; tl reads cell keys at their pre-state value",
                    self.op().name,
                    self.prog.key_text(self.op(), k),
                    self.prog.states[state as usize].name
                );
                return Err(self.fail(Some(ctx), Kind::Limit, "", msg));
            }
        }
        let key = Key { state: m.state, k0: self.key_rep(m.k0), k1: self.key_rep(m.k1) };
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
        let st = match target {
            LValue::Scalar(s) => s,
            LValue::Map(m) => m.state,
        };
        self.check_guards(ctx, stmt, st)?;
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
        ctx.written |= 1 << st;
        Ok(())
    }

    /// Before a write to state st: every guard on st must be implied by
    /// what this path has established.
    fn check_guards(&mut self, ctx: &mut Ctx<'a>, stmt: &'a Stmt, st: u8) -> R<()> {
        let op = self.op();
        let prog = self.prog;
        for og in &op.guards {
            let g = &prog.guards[og.guard as usize];
            if !g.states.contains(&st) {
                continue;
            }
            let ev = self.eval_cond(ctx, &og.cond, stmt)?;
            let mut holds = !ev.static_false;
            for e in &ev.cmps {
                if !holds {
                    break;
                }
                holds = self.implied(ctx, *e)?;
            }
            if !holds {
                let msg = format!(
                    "op `{}` writes `{}` in `{}` on a path that does not establish guard `{}` ({})",
                    op.name, prog.states[st as usize].name, stmt.text, g.name, g.text
                );
                return Err(self.fail(Some(ctx), Kind::Guard, &g.name, msg));
            }
        }
        Ok(())
    }

    /// Whether the path's facts imply the comparison.
    fn implied(&mut self, ctx: &Ctx<'a>, e: CmpEval) -> R<bool> {
        if e.op == CmpOp::Ne {
            // l != r holds when l > r or l < r is implied.
            let d = self.lin(ctx, e.l.sub(&e.r))?;
            let gt = self.lin(ctx, d.add_const(-1))?;
            if self.prove(ctx, &gt) {
                return Ok(true);
            }
            let d = self.lin(ctx, e.r.sub(&e.l))?;
            let lt = self.lin(ctx, d.add_const(-1))?;
            return Ok(self.prove(ctx, &lt));
        }
        let mut want = Ctx::new();
        self.assume_cmp(&mut want, e)?;
        for goal in &want.facts {
            if !self.prove(ctx, goal) {
                return Ok(false);
            }
        }
        Ok(true)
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
                // A u64 parameter is a key term too: equal ones share one
                // value, and one equal to a constant is that constant.
                let is_key = self.op().params[p as usize].ty.is_key();
                let p = if is_key { self.rep[p as usize] } else { p };
                if is_key && let Some(v) = self.class_val[p as usize] {
                    return Ok(Lin::constant(I512::from_u256(v)));
                }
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
            Expr::Sum(_) => unreachable!("the parser allows sum() only in invariants"),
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
            Expr::Sum(m) => {
                // sum(m) now: its pre-state value plus the change of every
                // entry this path touched (other entries are unchanged).
                let a = ctx.sum_atom[m as usize].expect("run_case makes an atom for every summed map");
                let mut v = Lin::variable(a as usize);
                for e in &ctx.entries {
                    if e.key.state == m {
                        let d = self.lin(ctx, e.value.sub(&Lin::variable(e.atom as usize)))?;
                        v = self.lin(ctx, v.add(&d))?;
                    }
                }
                Ok(v)
            }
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

    // --- two-state specs (docs/ARCHITECTURE.md) ------------------------------------------

    /// Every location the op's modifies clauses leave out is unchanged on
    /// this success path.
    fn check_modifies(&mut self, ctx: &mut Ctx<'a>) -> R<()> {
        let op = self.op();
        let Some(locs) = &op.modifies else { return Ok(()) };
        self.line = op.modifies_line;
        let reps: Vec<(u8, u8, u8, bool)> =
            locs.iter().map(|l| (l.state, self.key_rep(l.k0), self.key_rep(l.k1), l.k0 == KeyRef::None)).collect();
        let covered =
            |state: u8, k0: u8, k1: u8| reps.iter().any(|&(s, a, b, any)| s == state && (any || (a == k0 && b == k1)));
        let mut changed = Vec::new();
        for (i, st) in self.prog.states.iter().enumerate() {
            if st.kind == StateKind::Scalar && !covered(i as u8, NO_TERM, NO_TERM) {
                changed.push((ctx.scalars[i], Lin::variable(ctx.scalar_atom[i] as usize), AtomKind::Scalar(i as u8)));
            }
        }
        for e in &ctx.entries {
            if !covered(e.key.state, e.key.k0, e.key.k1) {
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
            Expr::Sum(_) => unreachable!("the parser allows sum() only in invariants"),
        })
    }

    // --- rendering for messages ----------------------------------------------------

    fn atom_name(&self, kind: AtomKind) -> String {
        let op = self.op();
        match kind {
            AtomKind::Param(p) => op.params[p as usize].name.clone(),
            AtomKind::Scalar(s) => self.prog.states[s as usize].name.clone(),
            AtomKind::Sum(m) => format!("sum({})", self.prog.states[m as usize].name),
            AtomKind::Map(k) => {
                let st = &self.prog.states[k.state as usize].name;
                if k.k1 == NO_TERM {
                    format!("{}[{}]", st, self.term_name(k.k0))
                } else {
                    format!("{}[{}][{}]", st, self.term_name(k.k0), self.term_name(k.k1))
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

/// One key term of an alias case: its id (a parameter index, or MAX_PARAMS
/// plus its index in Op::terms), type and constant value.
#[derive(Clone, Copy)]
struct KeyTerm {
    id: u8,
    ty: Ty,
    val: Option<U256>,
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
        Expr::Scalar(_) | Expr::Sum(_) => Some(I512::ZERO),
        Expr::Add(l, r) => eval_const(prog, l)?.checked_add(eval_const(prog, r)?),
        Expr::Sub(l, r) => eval_const(prog, l)?.checked_sub(eval_const(prog, r)?),
        Expr::Param(_) | Expr::Local(_) | Expr::Map(_) => unreachable!("the parser allows none in invariants"),
    }
}

/// The maps a linear invariant sums, each once.
fn summed_maps(prog: &Program) -> Vec<u8> {
    fn walk(prog: &Program, id: ExprId, out: &mut Vec<u8>) {
        match prog.exprs[id as usize] {
            Expr::Sum(m) => {
                if !out.contains(&m) {
                    out.push(m);
                }
            }
            Expr::Add(l, r) | Expr::Sub(l, r) => {
                walk(prog, l, out);
                walk(prog, r, out);
            }
            _ => {}
        }
    }
    let mut out = Vec::new();
    for inv in &prog.invariants {
        let InvKind::Scalar(cond) = &inv.kind else { continue };
        for a in cond {
            if let Atom::Cmp { l, r, .. } = *a {
                walk(prog, l, &mut out);
                walk(prog, r, &mut out);
            }
        }
    }
    out
}

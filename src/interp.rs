//! The executable spec: a direct interpreter of tl-ledger programs.
//!
//! State is a map from (variable, key, key) to u256 where absent means 0.
//! Arithmetic is checked: an overflow is a fault, which the checker has
//! proved cannot happen in an accepted program. A failed require reverts the
//! whole operation (writes are journaled and rolled back), so the interpreter
//! is transactional on its own, independent of the checker's
//! checks-before-effects rule that the native code relies on.

use std::collections::HashMap;

use crate::ast::*;
use crate::num::{I512, U256};

/// An address: a U256 below 2^160.
pub type Address = U256;

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug, Default)]
pub struct Key {
    pub state: u8,
    pub k0: Address,
    pub k1: Address,
}

impl Key {
    pub fn scalar(state: u8) -> Key {
        Key { state, ..Key::default() }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Outcome<'p> {
    Ok,
    /// The require's error name.
    Revert(&'p str),
    /// An arithmetic fault: impossible in an accepted program.
    Fault(&'static str),
}

/// What check_invariants reads: scalars and map sums, as integers.
pub trait View {
    fn scalar(&self, s: u8) -> U256;
    fn sum(&self, m: u8) -> I512;
}

#[derive(Clone, Default, Debug)]
pub struct State {
    pub cells: HashMap<Key, U256>,
}

impl State {
    pub fn get(&self, key: &Key) -> U256 {
        self.cells.get(key).copied().unwrap_or(U256::ZERO)
    }

    pub fn put(&mut self, key: Key, value: U256) {
        if value.is_zero() {
            self.cells.remove(&key);
        } else {
            self.cells.insert(key, value);
        }
    }
}

impl View for State {
    fn scalar(&self, s: u8) -> U256 {
        self.get(&Key::scalar(s))
    }

    fn sum(&self, m: u8) -> I512 {
        let mut total = I512::ZERO;
        for (k, v) in &self.cells {
            if k.state == m {
                total = total.checked_add(I512::from_u256(*v)).expect("a sum of u256 cells fits in i512");
            }
        }
        total
    }
}

enum Stop<'p> {
    Revert(&'p str),
    Fault(&'static str),
}

struct Frame<'a> {
    args: &'a [U256],
    locals: [U256; 16],
}

pub struct Interp<'p> {
    pub prog: &'p Program,
    pub state: State,
    journal: Vec<(Key, U256)>,
}

impl<'p> Interp<'p> {
    pub fn new(prog: &'p Program) -> Self {
        Interp { prog, state: State::default(), journal: Vec::new() }
    }

    pub fn find_op(&self, name: &str) -> Option<usize> {
        self.prog.op(name)
    }

    /// Run one operation. Address arguments must fit in 160 bits.
    pub fn call(&mut self, op_index: usize, args: &[U256]) -> Outcome<'p> {
        let prog = self.prog;
        let op = &prog.ops[op_index];
        assert_eq!(args.len(), op.params.len());
        for (p, a) in op.params.iter().zip(args) {
            match p.ty {
                Ty::Address => assert!(*a <= U256::MAX_ADDRESS, "address argument above 2^160"),
                Ty::U64 => assert!(*a <= U256::from_u64(u64::MAX), "u64 argument above 2^64 - 1"),
                Ty::U256 | Ty::Bytes32 => {}
            }
        }
        self.journal.clear();
        let mut frame = Frame { args, locals: [U256::ZERO; 16] };
        match self.exec_block(&mut frame, &op.body) {
            Ok(()) => Outcome::Ok,
            Err(stop) => {
                // Roll back in reverse order.
                while let Some((key, old)) = self.journal.pop() {
                    self.state.put(key, old);
                }
                match stop {
                    Stop::Revert(e) => Outcome::Revert(e),
                    Stop::Fault(f) => Outcome::Fault(f),
                }
            }
        }
    }

    fn exec_block(&mut self, f: &mut Frame, stmts: &'p [Stmt]) -> Result<(), Stop<'p>> {
        for stmt in stmts {
            match &stmt.kind {
                StmtKind::Require { cond, err } => {
                    if !self.eval_cond(f, cond)? {
                        return Err(Stop::Revert(err));
                    }
                }
                StmtKind::Let { local, expr } => f.locals[*local as usize] = self.eval(f, *expr)?,
                StmtKind::Assign { target, op, expr } => {
                    let rhs = self.eval(f, *expr)?;
                    let key = match *target {
                        LValue::Scalar(s) => Key::scalar(s),
                        LValue::Map(m) => self.map_key(f, m),
                    };
                    let cur = self.state.get(&key);
                    let value = match op {
                        AssignOp::Set => rhs,
                        AssignOp::Add => cur.checked_add(rhs).ok_or(Stop::Fault("overflow"))?,
                        AssignOp::Sub => cur.checked_sub(rhs).ok_or(Stop::Fault("underflow"))?,
                    };
                    self.journal.push((key, cur));
                    self.state.put(key, value);
                }
                StmtKind::If { cond, then, else_ } => {
                    if self.eval_cond(f, cond)? {
                        self.exec_block(f, then)?;
                    } else {
                        self.exec_block(f, else_)?;
                    }
                }
            }
        }
        Ok(())
    }

    /// Conjunctions short-circuit, as the native code does.
    fn eval_cond(&self, f: &Frame, cond: &[Atom]) -> Result<bool, Stop<'p>> {
        for a in cond {
            let holds = match *a {
                Atom::Addr { eq, a, b } => (f.args[a as usize] == f.args[b as usize]) == eq,
                Atom::Cmp { op, l, r } => {
                    let l = self.eval(f, l)?;
                    let r = self.eval(f, r)?;
                    op.holds(l, r)
                }
            };
            if !holds {
                return Ok(false);
            }
        }
        Ok(true)
    }

    fn eval(&self, f: &Frame, id: ExprId) -> Result<U256, Stop<'p>> {
        Ok(match self.prog.exprs[id as usize] {
            Expr::Lit(v) => v,
            Expr::Param(p) => f.args[p as usize],
            Expr::Local(l) => f.locals[l as usize],
            Expr::Scalar(s) => self.state.get(&Key::scalar(s)),
            Expr::Map(m) => self.state.get(&self.map_key(f, m)),
            Expr::Add(l, r) => self.eval(f, l)?.checked_add(self.eval(f, r)?).ok_or(Stop::Fault("overflow"))?,
            Expr::Sub(l, r) => self.eval(f, l)?.checked_sub(self.eval(f, r)?).ok_or(Stop::Fault("underflow"))?,
            Expr::Sum(_) => unreachable!("the parser allows sum() only in invariants"),
        })
    }
}

impl Interp<'_> {
    /// A key's value now. A cell key reads the current state, which is its
    /// pre-state value in an accepted program.
    fn key(&self, f: &Frame, k: KeyRef) -> U256 {
        match k {
            KeyRef::None => U256::ZERO,
            KeyRef::Param(p) => f.args[p as usize],
            KeyRef::Const(c) => self.prog.consts[c as usize].value,
            KeyRef::Cell { state, key } => self.state.get(&Key { state, k0: f.args[key as usize], k1: U256::ZERO }),
        }
    }

    fn map_key(&self, f: &Frame, m: MapRef) -> Key {
        Key { state: m.state, k0: self.key(f, m.k0), k1: self.key(f, m.k1) }
    }
}

/// The name of the first invariant that fails on view, or None. Invariants
/// are read over the integers.
pub fn check_invariants<'p>(prog: &'p Program, view: &impl View) -> Option<&'p str> {
    for inv in &prog.invariants {
        let holds = match &inv.kind {
            InvKind::Conserve { map, scalar } => view.sum(*map) == I512::from_u256(view.scalar(*scalar)),
            InvKind::Scalar(cond) => cond.iter().all(|a| match *a {
                Atom::Cmp { op, l, r } => match (eval_inv(prog, view, l), eval_inv(prog, view, r)) {
                    (Some(l), Some(r)) => op.holds(l, r),
                    _ => false,
                },
                Atom::Addr { .. } => unreachable!("no address atoms in invariants"),
            }),
        };
        if !holds {
            return Some(&inv.name);
        }
    }
    None
}

fn eval_inv(prog: &Program, view: &impl View, id: ExprId) -> Option<I512> {
    match prog.exprs[id as usize] {
        Expr::Lit(v) => Some(I512::from_u256(v)),
        Expr::Scalar(s) => Some(I512::from_u256(view.scalar(s))),
        Expr::Add(l, r) => eval_inv(prog, view, l)?.checked_add(eval_inv(prog, view, r)?),
        Expr::Sub(l, r) => eval_inv(prog, view, l)?.checked_sub(eval_inv(prog, view, r)?),
        Expr::Sum(m) => Some(view.sum(m)),
        Expr::Param(_) | Expr::Local(_) | Expr::Map(_) => unreachable!("the parser allows none in invariants"),
    }
}

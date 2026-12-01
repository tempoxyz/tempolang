/-
  The semantics of tl-ledger ops: interp.tl's interpreter as a total Lean
  function, statement by statement and in its evaluation order.

  - Arithmetic is checked u256: + faults past 2^256 - 1 (overflow), - below
    0 (underflow), * past 2^256 - 1 (overflow), / by zero (division by zero).
    Operands run left to right; the first fault stops the op.
  - A condition is a conjunction of comparisons, short-circuiting at the
    first false one (a later atom's fault never happens).
  - Keys are read when their cell is: a map cell's keys run first, k0 then
    k1, each against the state as it is then (parse.tl's KeyRef: a
    parameter, a constant, a scalar cell, a map cell).
  - An assignment runs its right side, then its keys, reads the cell, and
    for += / -= faults as + / - do; a write past 2^128 - 1 into a u128 cell
    is an overflow; the write lands at once, so a later read of the same
    cell (any alias) sees it.
  - require false is a revert with the require's name; a revert or a fault
    rolls the op back: the state is as before the op.
  - for x in xs runs its body once per element, x bound to it; walk runs
    its body for v = HEAD, then NEXT[v] (NEXT, for a scalar NEXT), while v
    is not 0, at most 2^24 times (interp.tl's IT_WALK_FUEL, the cap of
    gen0's loop), then stops. The reference's walk has no limit of its own:
    gas ends it, each link reading metered cells (at least 100 gas a read,
    so a 30M-gas transaction walks fewer than 300,000 links), far below the
    cap.
-/
import Ledger.Syntax
import Ledger.Store

namespace Ledger

inductive Stop where
  | revert (name : String)
  | overflow
  | underflow
  | divzero
  deriving Repr, Inhabited, DecidableEq

def upd (f : Nat → Nat) (i v : Nat) : Nat → Nat := fun j => if j = i then v else f j

/-- What an op runs in. args and locs are its argument and local slots; arrs
its array arguments; writes counts the cells it wrote (the journal). -/
structure Ctx where
  store : Store
  args : Nat → Nat
  locs : Nat → Nat
  arrs : Nat → List Nat
  writes : Nat

/-- An expression's value, or the fault that stops it. -/
def evalE (st : Store) (args locs : Nat → Nat) : Expr → Except Stop Nat
  | .lit v => .ok v
  | .arg i => .ok (args i)
  | .loc i => .ok (locs i)
  | .cell s k0 k1 => do
      let a ← evalE st args locs k0
      let b ← evalE st args locs k1
      .ok (st.get (s, a, b))
  | .add a b => do
      let x ← evalE st args locs a
      let y ← evalE st args locs b
      if x + y < W256 then .ok (x + y) else .error .overflow
  | .sub a b => do
      let x ← evalE st args locs a
      let y ← evalE st args locs b
      if y ≤ x then .ok (x - y) else .error .underflow
  | .mul a b => do
      let x ← evalE st args locs a
      let y ← evalE st args locs b
      if x * y < W256 then .ok (x * y) else .error .overflow
  | .div a b => do
      let x ← evalE st args locs a
      let y ← evalE st args locs b
      if y = 0 then .error .divzero else .ok (x / y)
  | .sum _ => .ok 0
  | .ksum _ _ => .ok 0
  | .bound => .ok 0
  | .bound2 => .ok 0

def Cmp.holds : Cmp → Nat → Nat → Bool
  | .le, a, b => a ≤ b
  | .lt, a, b => a < b
  | .ge, a, b => a ≥ b
  | .gt, a, b => a > b
  | .eq, a, b => a = b
  | .ne, a, b => a ≠ b

def Ctx.eval (c : Ctx) (e : Expr) : Except Stop Nat := evalE c.store c.args c.locs e

/-- A conjunction of atoms, short-circuiting. -/
def evalCond (c : Ctx) : List Atom → Except Stop Bool
  | [] => .ok true
  | a :: rest => do
      let x ← c.eval a.l
      let y ← c.eval a.r
      if a.op.holds x y then evalCond c rest else .ok false

def AOp.apply : AOp → Nat → Nat → Except Stop Nat
  | .set, _, v => .ok v
  | .add, cur, v => if cur + v < W256 then .ok (cur + v) else .error .overflow
  | .sub, cur, v => if v ≤ cur then .ok (cur - v) else .error .underflow

/-- An assignment's write: right side, keys, current value, new value, the
u128 check, then the write (journaled). -/
def assignStep (u128 : Nat → Bool) (st : Nat) (k0 k1 : Expr) (aop : AOp) (e : Expr) (c : Ctx) :
    Except Stop Ctx := do
  let v ← c.eval e
  let a ← c.eval k0
  let b ← c.eval k1
  let nv ← aop.apply (c.store.get (st, a, b)) v
  if u128 st && W128 ≤ nv then .error .overflow
  else .ok { c with store := c.store.set (st, a, b) nv, writes := c.writes + 1 }

def forLoop (f : Ctx → Except Stop Ctx) (ep : Nat) : List Nat → Ctx → Except Stop Ctx
  | [], c => .ok c
  | v :: vs, c => do
      let c' ← f { c with args := upd c.args ep v }
      forLoop f ep vs c'

def walkFuel : Nat := 16777216

/-- The walk's loop from cursor value v, with fuel iterations left; out of
fuel it stops, as gen0's loop does. -/
def walkLoop (f : Ctx → Except Stop Ctx) (ep next : Nat) (nextScalar : Bool) :
    Nat → Nat → Ctx → Except Stop Ctx
  | 0, _, c => .ok c
  | fuel + 1, v, c =>
    if v = 0 then .ok c
    else do
      let c' ← f { c with args := upd c.args ep v }
      let k0 := if nextScalar then 0 else c'.args ep
      walkLoop f ep next nextScalar fuel (c'.store.get (next, k0, 0)) c'

mutual
def execS (u128 : Nat → Bool) : Stmt → Ctx → Except Stop Ctx
  | .require cs name, c => do
      let ok ← evalCond c cs
      if ok then .ok c else .error (.revert name)
  | .letL i e, c => do
      let v ← c.eval e
      .ok { c with locs := upd c.locs i v }
  | .assign st k0 k1 aop e, c => assignStep u128 st k0 k1 aop e c
  | .ite cs t f, c => do
      let ok ← evalCond c cs
      if ok then execB u128 t c else execB u128 f c
  | .forIn ep ap body, c => forLoop (fun c' => execB u128 body c') ep (c.arrs ap) c
  | .walk ep head next ns body, c => do
      let v ← c.eval head
      walkLoop (fun c' => execB u128 body c') ep next ns walkFuel v c
def execB (u128 : Nat → Bool) : List Stmt → Ctx → Except Stop Ctx
  | [], c => .ok c
  | s :: rest, c => do
      let c' ← execS u128 s c
      execB u128 rest c'
end

inductive Outcome where
  | ok
  | stop (s : Stop)
  deriving Repr, Inhabited, DecidableEq

/-- Run op o of spec sp on arguments args (and array arguments arrs) in state
s: its outcome and the state after it (s itself unless it completed). -/
def runOp (sp : Spec) (o : Op) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    Outcome × Store :=
  match execB sp.u128 o.body { store := s, args, locs := fun _ => 0, arrs, writes := 0 } with
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, s)

/-- The state after the op (s on a revert or fault). -/
def step (sp : Spec) (o : Op) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) : Store :=
  (runOp sp o args arrs s).2

end Ledger

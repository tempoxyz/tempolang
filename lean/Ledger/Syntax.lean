/-
  tl-ledger's op language as the interpreter runs it (src-tl/interp.tl over
  src-tl/parse.tl's flat AST), as a Lean AST. The parser bridge
  (Ledger/Parse.lean) builds it from a spec's source; the semantics is
  Ledger/Semantics.lean.

  The AST keeps what decides an op's outcome and leaves out what does not:
  clauses (facts, modifies, ensures, completes, reverts), guards, node
  bindings, labels and types beyond the cell flags the interpreter reads.
  Several forms parse.tl tells apart run the same way and are one form here:
  an address parameter's equality (atom kind 1) is a comparison of two
  argument expressions, a bool cell b / !b is b == 1 / b == 0 (as parse.tl
  itself writes it), x * C and x / C by a constant are the general product
  and quotient (by a literal: the same value and the same overflow), and a
  scalar cell is the cell at keys (0, 0).
-/
namespace Ledger

/-- 2^256: u256 arithmetic faults at or past it. -/
def W256 : Nat := 2 ^ 256
/-- 2^128: a write past 2^128 - 1 into a u128 cell faults. -/
def W128 : Nat := 2 ^ 128

/-- Expressions: op bodies use lit .. div; invariants also sum, ksum and the
bound variables. A key is an expression too (a parameter, a constant, a
scalar cell, a map cell or a bound variable: parse.tl's KeyRef). -/
inductive Expr where
  | lit (v : Nat)
  | arg (i : Nat)
  | loc (i : Nat)
  | cell (st : Nat) (k0 k1 : Expr)
  | add (a b : Expr)
  | sub (a b : Expr)
  | mul (a b : Expr)
  | div (a b : Expr)
  | sum (st : Nat)
  | ksum (st : Nat) (k : Expr)
  | bound
  | bound2
  deriving Repr, Inhabited, DecidableEq

inductive Cmp where
  | le | lt | ge | gt | eq | ne
  deriving Repr, Inhabited, DecidableEq

structure Atom where
  op : Cmp
  l : Expr
  r : Expr
  deriving Repr, Inhabited, DecidableEq

inductive AOp where
  | set | add | sub
  deriving Repr, Inhabited, DecidableEq

inductive Stmt where
  /-- require c1 && .. else NAME; -/
  | require (c : List Atom) (name : String)
  /-- let x = e; into local slot i (each let has its own slot). -/
  | letL (i : Nat) (e : Expr)
  /-- st[k0][k1] (= | += | -=) e; (lit 0 for a missing key). -/
  | assign (st : Nat) (k0 k1 : Expr) (aop : AOp) (e : Expr)
  | ite (c : List Atom) (t f : List Stmt)
  /-- for x in arr { .. }: x is argument slot elem, arr the array parameter. -/
  | forIn (elem arr : Nat) (body : List Stmt)
  /-- walk v from HEAD next NEXT { .. }: v is argument slot cur. -/
  | walk (cur : Nat) (head : Expr) (next : Nat) (nextScalar : Bool) (body : List Stmt)
  deriving Repr, Inhabited

/-- A state or extern declaration (one numbering for both, as parse.tl). -/
structure StateDecl where
  name : String
  /-- 0 scalar, 1 map1, 2 map2 -/
  kind : Nat
  ext : Bool
  isBool : Bool
  /-- a u128 cell: a write past 2^128 - 1 faults -/
  u128 : Bool
  deriving Repr, Inhabited

/-- Parameter types as parse.tl codes them: 0 address, 1 u256, 2 u64,
3 bytes32, 4 u128. Roles: 0 a value, 1 an array, 2 a loop's element. -/
structure Param where
  name : String
  ty : Nat
  role : Nat
  deriving Repr, Inhabited

structure Op where
  name : String
  params : List Param
  body : List Stmt
  deriving Repr, Inhabited

/-- Invariant kinds as interp.tl checks them: 0 atoms, 1 sum(m) == scalar,
2 keyed atoms (for every value of the bound variable), 3 a step invariant
(old or when: about one op's transition, which the interpreter skips). -/
structure Inv where
  name : String
  kind : Nat
  atoms : List Atom
  sumSt : Nat := 0
  scalarSt : Nat := 0
  deriving Repr, Inhabited

structure Spec where
  name : String
  states : List StateDecl
  ops : List Op
  invs : List Inv
  deriving Repr, Inhabited

def Spec.u128 (sp : Spec) (st : Nat) : Bool :=
  match sp.states[st]? with
  | some d => d.u128
  | none => false

def Spec.stateIdx (sp : Spec) (n : String) : Nat :=
  (sp.states.findIdx? (·.name == n)).getD sp.states.length

def Spec.op? (sp : Spec) (n : String) : Option Op :=
  sp.ops.find? (·.name == n)

end Ledger

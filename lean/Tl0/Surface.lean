/-
  tl0's surface forms that the core spells with its parser forms
  (Tl0/Syntax.lean's Intr.elem, field, variant, cast and mark), shared by
  the parser, the printer and the generators so the three agree on them:

  * types: u8, u64, [T; n] and structs, with tl0c's layout (parse.tl
    decl_struct: each field at the next multiple of its alignment, 1 for u8
    and arrays of u8, else 8; a struct's size rounded up to 8, at least 8);
  * places: g, then [i] and .f steps; a step's address is Intr.elem
    (bounds-checked) or Intr.field over the one before, from the global's
    address (Expr.addr), and a scalar place is read and written with
    load8/load64/store8/store64 at it;
  * match: enum.tl's rewrite, an if/else chain over a hidden let of the
    scrutinee, each arm's test an || of == against its variants, and the
    last arm of a match that covers every variant a plain else (marked, so
    it prints back as that arm).
-/
import Tl0.Syntax

namespace Tl0.Surface

inductive STy where
  | u8
  | u64
  | arr (e : STy) (n : Nat)
  | st (name : String)
  deriving Repr, BEq, Inhabited

/-- struct name → fields in order -/
abbrev Structs := List (String × List (String × STy))

partial def STy.show : STy → String
  | .u8 => "u8" | .u64 => "u64"
  | .arr e n => s!"[{e.show}; {n}]"
  | .st n => n

partial def STy.align (ss : Structs) : STy → Nat
  | .u8 => 1 | .u64 => 8
  | .arr e _ => e.align ss
  | .st _ => 8

def roundTo (x m : Nat) : Nat := (x + m - 1) / m * m

mutual
partial def STy.size (ss : Structs) : STy → Nat
  | .u8 => 1 | .u64 => 8
  | .arr e n => n * e.size ss
  | .st n => structSize ss ((ss.lookup n).getD [])

/-- The fields' offsets and the struct's size. -/
partial def fieldOffsets (ss : Structs) (fs : List (String × STy)) : List (String × Nat × STy) × Nat :=
  let (acc, off) := fs.foldl (fun (acc, off) (f, t) =>
    let o := roundTo off (t.align ss)
    (acc ++ [(f, o, t)], o + t.size ss)) ([], 0)
  (acc, max 8 (roundTo off 8))

partial def structSize (ss : Structs) (fs : List (String × STy)) : Nat := (fieldOffsets ss fs).2
end

def field? (ss : Structs) (s f : String) : Option (Nat × STy) := do
  let fs ← ss.lookup s
  let (os, _) := fieldOffsets ss fs
  let (_, o, t) ← os.find? (·.1 == f)
  return (o, t)

/-- The core type of a global of surface type t. -/
def coreTy (ss : Structs) : STy → Ty
  | .u8 => .scalar .u8
  | .u64 => .scalar .u64
  | .arr .u8 n => .array .u8 n
  | .arr .u64 n => .array .u64 n
  | t => .agg t.show (t.size ss)

def isScalar : STy → Bool
  | .u8 | .u64 => true
  | _ => false

/-! Places -/

inductive Step where
  | idx (i : Expr)
  | fld (f : String)
  deriving Repr, BEq, Inhabited

/-- The address of g's place along steps, and its type. -/
def placeAddr (ss : Structs) (g : String) (t0 : STy) (steps : List Step) : Except String (Expr × STy) :=
  steps.foldlM (fun (a, t) st =>
    match st, t with
    | .idx i, .arr e n => pure (.intr (.elem n (e.size ss)) [a, i], e)
    | .fld f, .st s => match field? ss s f with
      | some (o, ft) => pure (.intr (.field f o) [a], ft)
      | none => throw s!"{s} has no field {f}"
    | .idx _, _ => throw s!"indexing a {t.show}"
    | .fld f, _ => throw s!"field {f} of a {t.show}") (Expr.addr g, t0)

/-- A scalar place read. -/
def load (a : Expr) : STy → Expr
  | .u8 => .intr .load8 [a]
  | _ => .intr .load64 [a]

/-- A scalar place written (a statement). -/
def store (a : Expr) (t : STy) (v : Expr) : Stmt :=
  .expr (.intr (if t == .u8 then .store8 else .store64) [a, v])

partial def placeGo : Expr → Option (String × List Step)
  | .addr g => some (g, [])
  | .intr (.elem _ _) [a, i] => (placeGo a).map fun (g, ss) => (g, ss ++ [.idx i])
  | .intr (.field f _) [a] => (placeGo a).map fun (g, ss) => (g, ss ++ [.fld f])
  | _ => none

/-- The place an address expression spells, root first: some (g, steps)
for one at least one step deep. -/
def placeView (e : Expr) : Option (String × List Step) :=
  match placeGo e with
  | some (_, []) => none
  | r => r

/-! match -/

/-- An arm's test: m == v1 || m == v2 ... -/
def armTest (m : String) (vs : List Expr) : Expr :=
  match vs with
  | [] => .num 0
  | v :: rest => rest.foldl (fun acc w => .bin .lor acc (.bin .eq (.var m) w)) (.bin .eq (.var m) v)

def matchChain (m : String) (wild : Option (List Stmt)) : List (List Expr × List Stmt) → List Stmt
  | [] => wild.getD []
  | [(vs, b)] => match wild with
    | some w => [.ite (armTest m vs) b w]
    | none => [.ite (.intr (.mark "arm") vs) b []]
  | (vs, b) :: rest => [.ite (armTest m vs) b (matchChain m wild rest)]

/-- match scrut { arms; _ => wild }: when wild is none the last arm is the
plain else (the arms cover every variant). -/
def matchStmt (m : String) (scrut : Expr) (arms : List (List Expr × List Stmt))
    (wild : Option (List Stmt)) : Stmt :=
  .ite (.intr (.mark "match") []) (.decl m scrut :: matchChain m wild arms) []

def testView (m : String) : Expr → Option (List Expr)
  | .bin .eq (.var x) v => if x == m then some [v] else none
  | .bin .lor a (.bin .eq (.var x) v) => if x == m then (testView m a).map (· ++ [v]) else none
  | _ => none

partial def chainView (m : String) : Stmt → Option (List (List Expr × List Stmt) × Option (List Stmt))
  | .ite (.intr (.mark "arm") vs) b [] => some ([(vs, b)], none)
  | .ite c b [st'] => do
    let vs ← testView m c
    match chainView m st' with
    | some (as, w) => some ((vs, b) :: as, w)
    | none => some ([(vs, b)], some [st'])
  | .ite c b w => do
    let vs ← testView m c
    some ([(vs, b)], some w)
  | _ => none

/-- The scrutinee, arms and wildcard of a lowered match. -/
def matchView : Stmt → Option (Expr × List (List Expr × List Stmt) × Option (List Stmt))
  | .ite (.intr (.mark "match") []) [.decl m scrut, st] [] =>
    (chainView m st).map fun (as, w) => (scrut, as, w)
  | _ => none

end Tl0.Surface

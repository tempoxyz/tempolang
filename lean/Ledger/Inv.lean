/-
  Invariants as interp.tl checks them after every op (it_check_invariants),
  over the integers; and the state digest drivers/interp.tl prints (the
  nonzero cell count and st_hash), for the differential fuzzer.
-/
import Ledger.Semantics

namespace Ledger

/-- An invariant expression's value (interp.tl eval_inv, I512 there: no
overflow at these sizes). b1, b2 are the bound variables. -/
def evalI (s : Store) (b1 b2 : Nat) : Expr → Int
  | .lit v => v
  | .arg _ => 0
  | .loc _ => 0
  | .cell st k0 k1 => s.get (st, (evalI s b1 b2 k0).toNat, (evalI s b1 b2 k1).toNat)
  | .add a b => evalI s b1 b2 a + evalI s b1 b2 b
  | .sub a b => evalI s b1 b2 a - evalI s b1 b2 b
  | .mul a b => evalI s b1 b2 a * evalI s b1 b2 b
  | .div a b => evalI s b1 b2 a / evalI s b1 b2 b
  | .sum st => s.sum st
  | .ksum st k => s.ksum st (evalI s b1 b2 k).toNat
  | .bound => b1
  | .bound2 => b2

def Cmp.holdsI : Cmp → Int → Int → Bool
  | .le, a, b => a ≤ b
  | .lt, a, b => a < b
  | .ge, a, b => a ≥ b
  | .gt, a, b => a > b
  | .eq, a, b => a = b
  | .ne, a, b => a ≠ b

def atomsHold (s : Store) (b : Nat) (as : List Atom) : Bool :=
  as.all fun a => a.op.holdsI (evalI s b 0 a.l) (evalI s b 0 a.r)

/-- The (state, key position) pairs a keyed invariant's expression reads by
its bound variable (interp.tl inv_keyed_sites). -/
def boundSites : Expr → List (Nat × Nat)
  | .cell st .bound _ => [(st, 0)]
  | .cell st _ .bound => [(st, 1)]
  | .ksum st .bound => [(st, 0)]
  | .add a b => boundSites a ++ boundSites b
  | .sub a b => boundSites a ++ boundSites b
  | .mul a _ => boundSites a
  | .div a _ => boundSites a
  | _ => []

def keyAt (c : Cell) : Nat → Nat
  | 0 => c.2.1
  | _ => c.2.2

def Inv.holds (s : Store) (i : Inv) : Bool :=
  match i.kind with
  | 0 => atomsHold s 0 i.atoms
  | 1 => (s.sum i.sumSt : Int) = s.get (i.scalarSt, 0, 0)
  | 2 =>
    atomsHold s 0 i.atoms &&
    i.atoms.all fun a => (boundSites a.l ++ boundSites a.r).all fun (st, pos) =>
      s.cells.all fun (c, _) => c.1 != st || atomsHold s (keyAt c pos) i.atoms
  | _ => true

/-- The first invariant that fails, if any. -/
def firstFailing (sp : Spec) (s : Store) : Option String :=
  (sp.invs.find? fun i => !i.holds s).map (·.name)

def FNV_OFF : UInt64 := 14695981039346656037
def FNV_PRIME : UInt64 := 1099511628211

def limbs (v : Nat) : List UInt64 := (List.range 4).map fun j => UInt64.ofNat (v / 2 ^ (64 * j))

/-- drivers/interp.tl's st_hash: the wrapping sum over nonzero cells of FNV
over (variable, key 0 limbs, key 1 limbs, value limbs). -/
def Store.hash (s : Store) : UInt64 :=
  s.cells.foldl (fun tot (c, v) =>
    let ws := [UInt64.ofNat c.1] ++ limbs c.2.1 ++ limbs c.2.2 ++ limbs v
    tot + ws.foldl (fun h w => (h ^^^ w) * FNV_PRIME) FNV_OFF) 0

end Ledger

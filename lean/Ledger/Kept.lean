/-
  The statements the invariant theorems (lean/Invariants/) make, and the
  lemmas that turn a decided check over a spec's AST into them.

  Kept sp P: P holds after every op of sp, on every argument, from every
  state where it held (an op that reverts or faults leaves the state as it
  was). By kept_run, P then holds after any sequence of sp's ops.
-/
import Ledger.LinInv
import Ledger.Frame

namespace Ledger

def Kept (sp : Spec) (P : Store → Prop) : Prop :=
  ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store), P s → P (step sp o args arrs s)

/-- The spec's invariant of that name (a default one when there is none). -/
def Spec.inv (sp : Spec) (n : String) : Inv := (sp.invs.find? (·.name == n)).getD default

/-- The spec's invariant n, as tlc run evaluates it, is kept by every op. -/
theorem kept_inv (sp : Spec) (n : String) (h : invKept sp (sp.inv n) = true) :
    Kept sp (fun s => (sp.inv n).holds s = true) :=
  invKept_sound sp _ h

/-- Every op passes the write test. -/
def allOps (sp : Spec) (t : WriteTest) : Bool := sp.ops.all fun o => okB t o.body

/-- No op lowers any cell of state v. -/
theorem kept_mono (sp : Spec) (v : Nat) (h : allOps sp (monoTest v) = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (v, a, b) ≤ (step sp o args arrs s).get (v, a, b) :=
  fun o ho args arrs s a b => mono_step sp o v (List.all_eq_true.mp h o ho) args arrs s a b

/-- No op raises any cell of state v. -/
theorem kept_anti (sp : Spec) (v : Nat) (h : allOps sp (antiTest v) = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step sp o args arrs s).get (v, a, b) ≤ s.get (v, a, b) :=
  fun o ho args arrs s a b => anti_step sp o v (List.all_eq_true.mp h o ho) args arrs s a b

/-- No op changes any cell of state v. -/
theorem kept_cells (sp : Spec) (v : Nat) (h1 : allOps sp (monoTest v) = true) (h2 : allOps sp (antiTest v) = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step sp o args arrs s).get (v, a, b) = s.get (v, a, b) :=
  fun o ho args arrs s a b => Nat.le_antisymm (kept_anti sp v h2 o ho args arrs s a b) (kept_mono sp v h1 o ho args arrs s a b)

/-- A cell of state v that holds k keeps k under every op. -/
theorem kept_once (sp : Spec) (v k : Nat) (h : allOps sp (onceTest v k) = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (v, a, b) = k → (step sp o args arrs s).get (v, a, b) = k :=
  fun o ho args arrs s a b hk => once_step sp o v k (List.all_eq_true.mp h o ho) args arrs s a b hk

/-- Every op keeps the form L exactly: from any state, not only where an
invariant holds. -/
theorem kept_lin_eq (sp : Spec) (L : Lin) (h : specKeeps sp L 0 false = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      linVal L (step sp o args arrs s) = linVal L s :=
  fun o ho args arrs s => (opKeeps_sound sp o L 0 false (List.all_eq_true.mp h o ho) args arrs s).1 rfl

/-- Every op keeps linVal L + k at most 0. -/
theorem kept_lin_le (sp : Spec) (L : Lin) (k : Int) (h : specKeeps sp L k true = true) :
    Kept sp (fun s => linVal L s + k ≤ 0) :=
  fun o ho args arrs s hs => (opKeeps_sound sp o L k true (List.all_eq_true.mp h o ho) args arrs s).2 rfl hs

/-- No op lowers the form L (a step invariant old(F) <= F, proved on every path). -/
theorem kept_up (sp : Spec) (L : Lin) (h : sp.ops.all (opUp L) = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      linVal L s ≤ linVal L (step sp o args arrs s) :=
  fun o ho args arrs s => opUp_sound sp o L (List.all_eq_true.mp h o ho) args arrs s

end Ledger

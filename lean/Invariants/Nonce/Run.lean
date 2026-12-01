/-
  Runs of a spec as the node drives it: its ops, in any order, on any
  arguments, with the host writing extern cells between them (the block
  timestamp, fork flags, extern verdicts) and never moving the clock back.
  Reach sp ts s t: t follows from s by such moves, state ts being the
  block timestamp. reach_inv lifts a property every move keeps to every run.
-/
import Ledger.Semantics

namespace Ledger.Run

/-- The host writes only extern states, and the block timestamp (scalar
state ts) never goes back. -/
def HostOk (sp : Spec) (ts : Nat) (st a b v : Nat) (s : Store) : Prop :=
  (sp.states[st]?.map (·.ext)) = some true ∧ ((st, a, b) = (ts, 0, 0) → s.get (ts, 0, 0) ≤ v)

inductive Reach (sp : Spec) (ts : Nat) : Store → Store → Prop
  | refl (s : Store) : Reach sp ts s s
  | op {s t : Store} (o : Op) (ho : o ∈ sp.ops) (args : Nat → Nat) (arrs : Nat → List Nat) :
      Reach sp ts (step sp o args arrs s) t → Reach sp ts s t
  | host {s t : Store} (st a b v : Nat) (h : HostOk sp ts st a b v s) :
      Reach sp ts (s.set (st, a, b) v) t → Reach sp ts s t

/-- A property every op and every host write keeps holds along every run. -/
theorem reach_inv {sp : Spec} {ts : Nat} (P : Store → Prop)
    (hop : ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store), P s → P (step sp o args arrs s))
    (hhost : ∀ (st a b v : Nat) (s : Store), HostOk sp ts st a b v s → P s → P (s.set (st, a, b) v)) :
    ∀ {s t : Store}, Reach sp ts s t → P s → P t := by
  intro s t h
  induction h with
  | refl => exact id
  | op o ho args arrs _ ih => exact fun hs => ih (hop o ho args arrs _ hs)
  | host st a b v hh _ ih => exact fun hs => ih (hhost st a b v _ hh hs)

/-- Runs compose. -/
theorem reach_trans {sp : Spec} {ts : Nat} : ∀ {s t u : Store}, Reach sp ts s t → Reach sp ts t u → Reach sp ts s u := by
  intro s t u h1 h2
  induction h1 with
  | refl => exact h2
  | op o ho args arrs _ ih => exact .op o ho args arrs (ih h2)
  | host st a b v hh _ ih => exact .host st a b v hh (ih h2)

end Ledger.Run

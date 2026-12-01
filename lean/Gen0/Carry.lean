/-
  The tip20_core invariants carry over to gen0's code. Every predicate
  Kept by the spec's ops (Ledger.Kept) is kept by the dispatcher
  tlg_tip20_core_call: when it returns anything but LR_FAULT, the hosts'
  store is one where the predicate holds (on LR_FAULT the caller rolls the
  op back). So the invariants proved on examples/tip20_core.tl
  (lean/Invariants/tip20_core.lean) hold of the node's tip20_core module, in
  particular supply conservation, sum(balance) == total_supply
  (call_conserves), and the cap's bounds (call_supply_bound, call_cap_bound).
-/
import Gen0.Call
import Invariants.tip20_core

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

/-- The dispatcher's result keeps P: anything but LR_FAULT leaves a store where P holds. -/
def KeepsPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (P : Ledger.Store → Prop) : Post Word :=
  fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧ (ret ≠ LR_FAULT → ∃ S', H.Rel m S' ∧ P S')

theorem call_keeps {E : Env} (M : ModC E) {op a : Word} (H : Host E (Own M.wb a.toNat 256)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 256) (hdisj : a.toNat + 256 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 4 ≤ maxDepth)
    {P : Ledger.Store → Prop} (hK : Ledger.Kept Ledger.Specs.tip20_core P) (hP : P S) :
    Wp E (.call "tlg_tip20_core_call" [op, a]) σ (KeepsPost H σ P) := by
  refine (call_refines M H σ S arrs ha hdisj hz hR hdep).mono ?_
  intro o τ h
  cases hod : Ledger.Specs.tip20_core.ops[op.toNat]? with
  | some od =>
    simp only [CallPost, hod] at h
    obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
    refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
    have hmem : od ∈ Ledger.Specs.tip20_core.ops := List.mem_of_getElem? hod
    have hstep := hK od hmem (argv σ.mem a.toNat) arrs S hP
    unfold Ledger.step at hstep
    revert hM hstep
    unfold Matches
    rcases Ledger.runOp Ledger.Specs.tip20_core od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
    · exact fun ⟨_, hR'⟩ hs => ⟨S', hR', hs⟩
    · rcases x with n | _ | _ | _
      · exact fun ⟨_, hR'⟩ _ => ⟨S, hR', hP⟩
      · exact fun h _ => absurd h hne
      · exact fun h _ => absurd h hne
      · exact fun h _ => h.elim
  | none =>
    simp only [CallPost, hod] at h
    obtain ⟨h1, h2⟩ := h
    exact ⟨LR_FAULT, τ.mem, τ.carry, h1, by rw [h2], fun hne => absurd rfl hne⟩

theorem conserve_holds (s : Ledger.Store) :
    (Ledger.Specs.tip20_core.inv "conserve").holds s = true ↔ (s.sum 0 : Int) = s.get (2, 0, 0) := by
  simp [Ledger.Spec.inv, Ledger.Specs.tip20_core, Ledger.Inv.holds]

theorem supply_bound_holds (s : Ledger.Store) :
    (Ledger.Specs.tip20_core.inv "supply_bound").holds s = true ↔ s.get (2, 0, 0) ≤ s.get (3, 0, 0) := by
  simp [Ledger.Spec.inv, Ledger.Specs.tip20_core, Ledger.Inv.holds, Ledger.atomsHold, Ledger.evalI, Ledger.Cmp.holdsI]

theorem cap_bound_holds (s : Ledger.Store) :
    (Ledger.Specs.tip20_core.inv "cap_bound").holds s = true ↔ s.get (3, 0, 0) ≤ U128MAX := by
  simp [Ledger.Spec.inv, Ledger.Specs.tip20_core, Ledger.Inv.holds, Ledger.atomsHold, Ledger.evalI, Ledger.Cmp.holdsI, U128MAX,
    decide_eq_true_eq]
  exact ⟨fun h => by have := of_decide_eq_true h; omega, fun h => decide_eq_true (by omega)⟩

/-- Supply conservation, carried to gen0's code: from a store where the balances sum to the total
supply, every op the dispatcher runs that does not fault (LR_FAULT, which the caller rolls back)
leaves a store where they still do. -/
theorem call_conserves {E : Env} (M : ModC E) {op a : Word} (H : Host E (Own M.wb a.toNat 256)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 256) (hdisj : a.toNat + 256 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 4 ≤ maxDepth)
    (hS : (S.sum 0 : Int) = S.get (2, 0, 0)) :
    Wp E (.call "tlg_tip20_core_call" [op, a]) σ (KeepsPost H σ fun S' => (S'.sum 0 : Int) = S'.get (2, 0, 0)) := by
  refine (call_keeps M H σ S arrs ha hdisj hz hR hdep Invariants.tip20_core_conserve ((conserve_holds S).2 hS)).mono ?_
  rintro o τ ⟨ret, m, c, h1, h2, h3⟩
  exact ⟨ret, m, c, h1, h2, fun hne => (h3 hne).imp fun S' ⟨hr, hc⟩ => ⟨hr, (conserve_holds S').1 hc⟩⟩

/-- total_supply <= supply_cap, carried the same way. -/
theorem call_supply_bound {E : Env} (M : ModC E) {op a : Word} (H : Host E (Own M.wb a.toNat 256)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 256) (hdisj : a.toNat + 256 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 4 ≤ maxDepth)
    (hS : S.get (2, 0, 0) ≤ S.get (3, 0, 0)) :
    Wp E (.call "tlg_tip20_core_call" [op, a]) σ (KeepsPost H σ fun S' => S'.get (2, 0, 0) ≤ S'.get (3, 0, 0)) := by
  refine (call_keeps M H σ S arrs ha hdisj hz hR hdep Invariants.tip20_core_supply_bound
    ((supply_bound_holds S).2 hS)).mono ?_
  rintro o τ ⟨ret, m, c, h1, h2, h3⟩
  exact ⟨ret, m, c, h1, h2, fun hne => (h3 hne).imp fun S' ⟨hr, hc⟩ => ⟨hr, (supply_bound_holds S').1 hc⟩⟩

/-- supply_cap <= u128::MAX, carried the same way. -/
theorem call_cap_bound {E : Env} (M : ModC E) {op a : Word} (H : Host E (Own M.wb a.toNat 256)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 256) (hdisj : a.toNat + 256 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 4 ≤ maxDepth)
    (hS : S.get (3, 0, 0) ≤ U128MAX) :
    Wp E (.call "tlg_tip20_core_call" [op, a]) σ (KeepsPost H σ fun S' => S'.get (3, 0, 0) ≤ U128MAX) := by
  refine (call_keeps M H σ S arrs ha hdisj hz hR hdep Invariants.tip20_core_cap_bound
    ((cap_bound_holds S).2 hS)).mono ?_
  rintro o τ ⟨ret, m, c, h1, h2, h3⟩
  exact ⟨ret, m, c, h1, h2, fun hne => (h3 hne).imp fun S' ⟨hr, hc⟩ => ⟨hr, (cap_bound_holds S').1 hc⟩⟩

end Gen0

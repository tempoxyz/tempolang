/-
  The tip20_node invariants carry over to gen0's code. Every predicate
  Kept by the spec's ops is kept by the dispatcher tlg_tip20_node_call:
  when it returns anything but LR_FAULT, the hosts' store is one where the
  predicate holds (on LR_FAULT the caller rolls the op back). More: every
  relation each op's step satisfies (call_steps) holds between the store
  before and the store after. The node module's ops never move supply or
  balances (the reference's transfer, mint and burn run in the node's step
  after the op, outside gen0's module), proved on the spec as
  Invariants.tip20_node_supply_kept and _balance_kept; carried here as
  call_supply_kept, and with it supply conservation (call_conserves) and
  the cap's bounds.
-/
import Gen0.T20N.Call
import Invariants.tip20_node

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

/-- The dispatcher's result relates S to the store after: anything but LR_FAULT leaves a store S'
with R S S'. -/
def StepPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store)
    (R : Ledger.Store → Ledger.Store → Prop) : Post Word :=
  fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧
    (ret ≠ Gen0.LR_FAULT → ∃ S', H.Rel m S' ∧ R S S')

theorem call_steps {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    {R : Ledger.Store → Ledger.Store → Prop} (hrefl : R S S)
    (hstep : ∀ o ∈ Ledger.Specs.tip20_node.ops, R S (Ledger.step Ledger.Specs.tip20_node o (argv σ.mem a.toNat) arrs S)) :
    Wp E (.call "tlg_tip20_node_call" [op, a]) σ (StepPost H σ S R) := by
  refine (call_refines M F H σ S arrs hA hz hI hR hdep).mono ?_
  intro o τ h
  cases hod : Ledger.Specs.tip20_node.ops[op.toNat]? with
  | some od =>
    simp only [CallPost, hod] at h
    obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
    refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
    have hs := hstep od (List.mem_of_getElem? hod)
    unfold Ledger.step at hs
    revert hM hs
    unfold Matches
    rcases Ledger.runOp Ledger.Specs.tip20_node od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
    · exact fun ⟨_, hR'⟩ hs => ⟨S', hR', hs⟩
    · rcases x with n | _ | _ | _
      · exact fun ⟨_, hR'⟩ _ => ⟨S, hR', hrefl⟩
      · exact fun h _ => absurd h hne
      · exact fun h _ => absurd h hne
      · exact fun h _ => h.elim
  | none =>
    simp only [CallPost, hod] at h
    obtain ⟨h1, h2⟩ := h
    exact ⟨Gen0.LR_FAULT, τ.mem, τ.carry, h1, by rw [h2], fun hne => absurd rfl hne⟩

/-- Every predicate the spec's ops keep, kept by the dispatcher. -/
theorem call_keeps {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    {P : Ledger.Store → Prop} (hK : Ledger.Kept Ledger.Specs.tip20_node P) (hP : P S) :
    Wp E (.call "tlg_tip20_node_call" [op, a]) σ (StepPost H σ S fun _ S' => P S') :=
  call_steps M F H σ S arrs hA hz hI hR hdep hP fun o ho => hK o ho _ arrs S hP

/-- The node module never moves supply or a balance, carried to gen0's code: every op the dispatcher
runs that does not fault leaves total_supply (state 4) and every balance (state 5) as they were. -/
theorem call_supply_kept {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_call" [op, a]) σ (StepPost H σ S fun S S' =>
      (∀ x y, S'.get (4, x, y) = S.get (4, x, y)) ∧ ∀ x y, S'.get (5, x, y) = S.get (5, x, y)) :=
  call_steps M F H σ S arrs hA hz hI hR hdep ⟨fun _ _ => rfl, fun _ _ => rfl⟩ fun o ho =>
    ⟨fun x y => Invariants.tip20_node_supply_kept.2 o ho _ arrs S x y,
     fun x y => Invariants.tip20_node_balance_kept.2 o ho _ arrs S x y⟩

theorem conserve_holds (s : Ledger.Store) :
    (Ledger.Specs.tip20_node.inv "conserve").holds s = true ↔ (s.sum 5 : Int) = s.get (4, 0, 0) := by
  simp [Ledger.Spec.inv, Ledger.Specs.tip20_node, Ledger.Inv.holds]

/-- Supply conservation, carried to gen0's tip20_node code: from a store where the balances sum to
the total supply, every op the dispatcher runs that does not fault leaves a store where they still do. -/
theorem call_conserves {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    (hS : (S.sum 5 : Int) = S.get (4, 0, 0)) :
    Wp E (.call "tlg_tip20_node_call" [op, a]) σ (StepPost H σ S fun _ S' => (S'.sum 5 : Int) = S'.get (4, 0, 0)) := by
  refine (call_keeps M F H σ S arrs hA hz hI hR hdep Invariants.tip20_node_conserve ((conserve_holds S).2 hS)).mono ?_
  rintro o τ ⟨ret, m, c, h1, h2, h3⟩
  exact ⟨ret, m, c, h1, h2, fun hne => (h3 hne).imp fun S' ⟨hr, hc⟩ => ⟨hr, (conserve_holds S').1 hc⟩⟩

end Gen0.T20N

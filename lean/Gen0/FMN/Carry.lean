/-
  The fee_manager_node invariants carry over to gen0's code. As for
  tip20_node (Gen0/T20N/Carry.lean), with the embedder's journal for the
  rollback ops (Gen0/FMN/Journal.lean): every relation each of the spec's
  ops satisfies between the store before and after holds of the dispatcher
  tlg_fee_manager_node_call, between the start store and the store the
  embedder is left with. That store is in memory after an op that
  completes or reverts with nothing written, and in the embedder's rollback
  (Journal.undo) after a rollback op's revert. On LR_FAULT the caller rolls
  the op back. call_lp carries the spec's invariant lp (Invariants.fee_manager_node_lp).
-/
import Gen0.FMN.Call
import Invariants.fee_manager_node

set_option linter.unusedSimpArgs false

namespace Gen0.FMN
open Tl0

/-- The dispatcher's result over a journal: anything but LR_FAULT leaves a store S' with R S S',
held by the memory, or after a revert by the embedder's rollback of it. -/
def StepPostJ {E : Env} {O : Nat → Prop} (H : Host E O) (J : Journal H) (σ : State) (S : Ledger.Store)
    (R : Ledger.Store → Ledger.Store → Prop) : Post Word :=
  fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧
    (ret ≠ Gen0.LR_FAULT → ∃ S', R S S' ∧ (H.Rel m S' ∨ (ret ≠ 0 ∧ H.Rel (J.undo m) S')))

theorem call_steps {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    {R : Ledger.Store → Ledger.Store → Prop} (hrefl : R S S)
    (hstep : ∀ o ∈ Ledger.Specs.fee_manager_node.ops,
      R S (Ledger.step Ledger.Specs.fee_manager_node o (argv σ.mem a.toNat) arrs S)) :
    Wp E (.call "tlg_fee_manager_node_call" [op, a]) σ (StepPostJ H J σ S R) := by
  refine (call_refines M F (H.withJournal J S) σ S arrs hA hz hI ⟨hR, hJ⟩ hdep).mono ?_
  intro o τ h
  cases hod : Ledger.Specs.fee_manager_node.ops[op.toNat]? with
  | some od =>
    simp only [CallPost, hod] at h
    have hs := hstep od (List.mem_of_getElem? hod)
    unfold Ledger.step at hs
    split at h
    · obtain ⟨ret, m, c, rfl, rfl, hM⟩ := OpPostRB.journal h
      refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
      revert hM hs
      unfold MatchesJ
      rcases Ledger.runOp Ledger.Specs.fee_manager_node od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
      · exact fun hs ⟨_, hR'⟩ => ⟨S', hs, Or.inl hR'⟩
      · rcases x with n | _ | _ | _
        · intro _ ⟨he, hR'⟩
          refine ⟨S, hrefl, Or.inr ⟨fun h0 => ?_, hR'⟩⟩
          subst h0
          revert he; unfold errCode; split <;> simp
        · exact fun _ h => absurd h hne
        · exact fun _ h => absurd h hne
        · exact fun _ h => h.elim
    · obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
      refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
      revert hM hs
      unfold Matches
      rcases Ledger.runOp Ledger.Specs.fee_manager_node od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
      · exact fun hs ⟨_, hR'⟩ => ⟨S', hs, Or.inl hR'.1⟩
      · rcases x with n | _ | _ | _
        · exact fun _ ⟨_, hR'⟩ => ⟨S, hrefl, Or.inl hR'.1⟩
        · exact fun _ h => absurd h hne
        · exact fun _ h => absurd h hne
        · exact fun _ h => h.elim
  | none =>
    simp only [CallPost, hod] at h
    obtain ⟨h1, h2⟩ := h
    exact ⟨Gen0.LR_FAULT, τ.mem, τ.carry, h1, by rw [h2], fun hne => absurd rfl hne⟩

/-- Every predicate the spec's ops keep, kept by the dispatcher over the journal. -/
theorem call_keeps {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    {P : Ledger.Store → Prop} (hK : Ledger.Kept Ledger.Specs.fee_manager_node P) (hP : P S) :
    Wp E (.call "tlg_fee_manager_node_call" [op, a]) σ (StepPostJ H J σ S fun _ S' => P S') :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hP fun o ho => hK o ho _ arrs S hP

/-- fee_manager_node's invariant lp, carried to gen0's code. -/
theorem call_lp {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth) (hS : (Ledger.Specs.fee_manager_node.inv "lp").holds S = true) :
    Wp E (.call "tlg_fee_manager_node_call" [op, a]) σ
      (StepPostJ H J σ S fun _ S' => (Ledger.Specs.fee_manager_node.inv "lp").holds S' = true) :=
  call_keeps M F H J σ S arrs hA hz hI hR hJ hdep Invariants.fee_manager_node_lp hS

end Gen0.FMN

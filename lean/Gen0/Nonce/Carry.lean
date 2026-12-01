/-
  The nonce invariants carry over to gen0's code. Every relation each of
  the spec's ops satisfies between the store before and after (call_steps),
  and every predicate the ops keep (call_keeps, Ledger.Kept), holds of the
  dispatcher tlg_nonce_call: when it returns anything but LR_FAULT (which
  the caller rolls back), the hosts' store after is related to the one
  before. In particular 2D nonces never decrease (call_nonce_mono: no replay).
-/
import Gen0.Nonce.Call
import Invariants.nonce

set_option linter.unusedSimpArgs false

namespace Gen0.Nonce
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
    (hstep : ∀ o ∈ Ledger.Specs.nonce.ops, R S (Ledger.step Ledger.Specs.nonce o (argv σ.mem a.toNat) arrs S)) :
    Wp E (.call "tlg_nonce_call" [op, a]) σ (StepPost H σ S R) := by
  refine (call_refines M F H σ S arrs hA hz hI hR hdep).mono ?_
  intro o τ h
  cases hod : Ledger.Specs.nonce.ops[op.toNat]? with
  | some od =>
    simp only [CallPost, hod] at h
    obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
    refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
    have hs := hstep od (List.mem_of_getElem? hod)
    unfold Ledger.step at hs
    revert hM hs
    unfold Matches
    rcases Ledger.runOp Ledger.Specs.nonce od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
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
    {P : Ledger.Store → Prop} (hK : Ledger.Kept Ledger.Specs.nonce P) (hP : P S) :
    Wp E (.call "tlg_nonce_call" [op, a]) σ (StepPost H σ S fun _ S' => P S') :=
  call_steps M F H σ S arrs hA hz hI hR hdep hP fun o ho => hK o ho _ arrs S hP

/-- No replay, carried to gen0's code: every op the dispatcher runs that does not fault leaves every
2D nonce (state 0) at least where it was (Invariants.nonce_nonce_mono). -/
theorem call_nonce_mono {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_nonce_call" [op, a]) σ (StepPost H σ S fun S S' => ∀ x y, S.get (0, x, y) ≤ S'.get (0, x, y)) :=
  call_steps M F H σ S arrs hA hz hI hR hdep (fun _ _ => Nat.le_refl _) fun o ho x y =>
    Invariants.nonce_nonce_mono.2 o ho _ arrs S x y

/-- The expiring-nonce ring pointer's bound, carried to gen0's code (Invariants.nonce_ptr_bound). -/
theorem call_ptr_bound {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    (hS : (Ledger.Specs.nonce.inv "ptr_bound").holds S = true) :
    Wp E (.call "tlg_nonce_call" [op, a]) σ
      (StepPost H σ S fun _ S' => (Ledger.Specs.nonce.inv "ptr_bound").holds S' = true) :=
  call_keeps M F H σ S arrs hA hz hI hR hdep Invariants.nonce_ptr_bound hS

end Gen0.Nonce

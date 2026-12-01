/-
  The tip403_registry invariants carry over to gen0's code, over the
  embedder's journal for the rollback op create_policy_with_accounts
  (Gen0/T403/Journal.lean), as for account_keychain (Gen0/AK/Carry.lean),
  for a host whose array words hold the calls' arrays (ArrArg). Carried: a
  set binding stays set (call_binding_once), the policy counter stays in its
  bound (call_counter_bound) and never goes down (call_counter_mono), a
  created id fits a u64 (call_created_fit), and a created policy's records
  never change (call_records_once).
-/
import Gen0.T403.Call
import Invariants.tip403_registry
import Invariants.Policy.Registry

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

def StepPostJ {E : Env} {O : Nat → Prop} (H : Host E O) (J : Journal H) (σ : State) (S : Ledger.Store)
    (R : Ledger.Store → Ledger.Store → Prop) : Post Word :=
  fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧
    (ret ≠ Gen0.LR_FAULT → ∃ S', R S S' ∧ (H.Rel m S' ∨ (ret ≠ 0 ∧ H.Rel (J.undo m) S')))

theorem errCode_ne_zero {n : String} {ret : Word} (h : errCode n = some ret) : ret ≠ 0 := by
  intro h0; subst h0; revert h; unfold errCode; split <;> simp

theorem call_steps {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hArr3 : op.toNat = 1 → ArrArg H 3 (arrs 3)) (hArr1 : op.toNat = 9 → ArrArg H 1 (arrs 1))
    {R : Ledger.Store → Ledger.Store → Prop} (hrefl : R S S)
    (hstep : ∀ o ∈ Ledger.Specs.tip403_registry.ops,
      R S (Ledger.step Ledger.Specs.tip403_registry o (argv σ.mem a.toNat) arrs S)) :
    Wp E (.call "tlg_tip403_registry_call" [op, a]) σ (StepPostJ H J σ S R) := by
  refine (call_refines M F (H.withJournal J S) σ S arrs hA hz hI ⟨hR, hJ⟩ hdep (fun h => (hArr3 h).journal J S) (fun h => (hArr1 h).journal J S)).mono ?_
  intro o τ h
  cases hod : Ledger.Specs.tip403_registry.ops[op.toNat]? with
  | some od =>
    simp only [CallPost, hod] at h
    have hs := hstep od (List.mem_of_getElem? hod)
    unfold Ledger.step at hs
    split at h
    · obtain ⟨ret, m, c, rfl, rfl, hM⟩ := OpPostRB.journal h
      refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
      revert hM hs
      unfold MatchesJ
      rcases Ledger.runOp Ledger.Specs.tip403_registry od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
      · exact fun hs ⟨_, hR'⟩ => ⟨S', hs, Or.inl hR'⟩
      · rcases x with n | _ | _ | _
        · exact fun _ ⟨he, hR'⟩ => ⟨S, hrefl, Or.inr ⟨errCode_ne_zero he, hR'⟩⟩
        · exact fun _ h => absurd h hne
        · exact fun _ h => absurd h hne
        · exact fun _ h => h.elim
    · obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
      refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
      revert hM hs
      unfold Matches
      rcases Ledger.runOp Ledger.Specs.tip403_registry od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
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
    (hArr3 : op.toNat = 1 → ArrArg H 3 (arrs 3)) (hArr1 : op.toNat = 9 → ArrArg H 1 (arrs 1))
    {P : Ledger.Store → Prop} (hK : Ledger.Kept Ledger.Specs.tip403_registry P) (hP : P S) :
    Wp E (.call "tlg_tip403_registry_call" [op, a]) σ (StepPostJ H J σ S fun _ S' => P S') :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hArr3 hArr1 hP fun o ho => hK o ho _ arrs S hP


/-- A set binding stays set (Invariants.tip403_registry_binding_once). -/
theorem call_binding_once {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hArr3 : op.toNat = 1 → ArrArg H 3 (arrs 3)) (hArr1 : op.toNat = 9 → ArrArg H 1 (arrs 1)) :
    Wp E (.call "tlg_tip403_registry_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ x y, S.get (15, x, y) = 1 → S'.get (15, x, y) = 1) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hArr3 hArr1 (fun _ _ h => h)
    fun o ho x y h => Invariants.tip403_registry_binding_once.2 o ho _ arrs S x y h

/-- The policy counter stays in its bound (Invariants.Policy.tip403_registry_counter_bound). -/
theorem call_counter_bound {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hArr3 : op.toNat = 1 → ArrArg H 3 (arrs 3)) (hArr1 : op.toNat = 9 → ArrArg H 1 (arrs 1))
    (hS : (Ledger.Specs.tip403_registry.inv "counter_bound").holds S = true) :
    Wp E (.call "tlg_tip403_registry_call" [op, a]) σ
      (StepPostJ H J σ S fun _ S' => (Ledger.Specs.tip403_registry.inv "counter_bound").holds S' = true) :=
  call_keeps M F H J σ S arrs hA hz hI hR hJ hdep hArr3 hArr1 Invariants.Policy.tip403_registry_counter_bound hS

/-- A created policy id fits a u64 (Invariants.Policy.tip403_registry_created_fit). -/
theorem call_created_fit {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hArr3 : op.toNat = 1 → ArrArg H 3 (arrs 3)) (hArr1 : op.toNat = 9 → ArrArg H 1 (arrs 1))
    (hS : (Ledger.Specs.tip403_registry.inv "created_fit").holds S = true) :
    Wp E (.call "tlg_tip403_registry_call" [op, a]) σ
      (StepPostJ H J σ S fun _ S' => (Ledger.Specs.tip403_registry.inv "created_fit").holds S' = true) :=
  call_keeps M F H J σ S arrs hA hz hI hR hJ hdep hArr3 hArr1 Invariants.Policy.tip403_registry_created_fit hS

/-- The policy counter never goes down (Invariants.Policy.tip403_registry_counter_mono). -/
theorem call_counter_mono {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hArr3 : op.toNat = 1 → ArrArg H 3 (arrs 3)) (hArr1 : op.toNat = 9 → ArrArg H 1 (arrs 1)) :
    Wp E (.call "tlg_tip403_registry_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => S.get (0, 0, 0) ≤ S'.get (0, 0, 0)) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hArr3 hArr1 (Nat.le_refl _)
    fun o ho => Invariants.Policy.tip403_registry_counter_mono o ho _ arrs S

/-- A created policy's records (type, admin, compound sub-policies) never change (Invariants.Policy.tip403_registry_records_once). -/
theorem call_records_once {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth)
    (hArr3 : op.toNat = 1 → ArrArg H 3 (arrs 3)) (hArr1 : op.toNat = 9 → ArrArg H 1 (arrs 1)) :
    Wp E (.call "tlg_tip403_registry_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ id b, (id < S.get (0, 0, 0) ∨ id < 2) → ∀ st ∈ [1, 4, 5, 6], S'.get (st, id, b) = S.get (st, id, b)) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hArr3 hArr1 (fun _ _ _ _ _ => rfl)
    fun o ho id b hid st hst => Invariants.Policy.tip403_registry_records_once o ho _ arrs S id b hid st hst

end Gen0.T403

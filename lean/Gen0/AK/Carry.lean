/-
  The account_keychain invariants carry over to gen0's code. As for
  fee_manager_node (Gen0/FMN/Carry.lean), with the embedder's journal for
  the rollback ops (Gen0/AK/Journal.lean): every relation each of the spec's
  ops satisfies between the store before and after holds of the dispatcher
  tlg_account_keychain_call, between the start store and the store the
  embedder is left with (in memory after an op that completes or reverts
  with nothing written, in the embedder's rollback after a rollback op's
  revert; on LR_FAULT the caller rolls the op back).

  Carried (lean/Invariants/Keychain/ and Invariants/account_keychain.lean
  prove them on the spec): a burned witness stays burned (call_witness_burned),
  a revoked key stays revoked (call_revoked_once) and never gets an expiry
  back (call_revoked_dead), a limit row's max stays a u128 (call_max_u128), a
  changed grant cell was changed by a caller who passed ensure_admin_caller,
  at its own row (call_grant_authority); and a spend the dispatcher accepts
  (authorize_transfer or authorize_approve returning 0) was made with a live
  key, within its limit (call_xfer_ok, call_approve_ok), so a revoked or
  expired key never spends (call_xfer_refused, call_approve_refused).
-/
import Gen0.AK.Call
import Invariants.account_keychain
import Invariants.Keychain.Revoke
import Invariants.Keychain.Limits
import Invariants.Keychain.Grant

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-- The dispatcher's result over a journal: anything but LR_FAULT leaves a store S' with R S S',
held by the memory, or after a revert by the embedder's rollback of it. -/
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
    {R : Ledger.Store → Ledger.Store → Prop} (hrefl : R S S)
    (hstep : ∀ o ∈ Ledger.Specs.account_keychain.ops,
      R S (Ledger.step Ledger.Specs.account_keychain o (argv σ.mem a.toNat) arrs S)) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ (StepPostJ H J σ S R) := by
  refine (call_refines M F (H.withJournal J S) σ S arrs hA hz hI ⟨hR, hJ⟩ hdep).mono ?_
  intro o τ h
  cases hod : Ledger.Specs.account_keychain.ops[op.toNat]? with
  | some od =>
    simp only [CallPost, hod] at h
    have hs := hstep od (List.mem_of_getElem? hod)
    unfold Ledger.step at hs
    split at h
    · obtain ⟨ret, m, c, rfl, rfl, hM⟩ := OpPostRB.journal h
      refine ⟨ret, m, c, rfl, rfl, fun hne => ?_⟩
      revert hM hs
      unfold MatchesJ
      rcases Ledger.runOp Ledger.Specs.account_keychain od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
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
      rcases Ledger.runOp Ledger.Specs.account_keychain od (argv σ.mem a.toNat) arrs S with ⟨_ | x, S'⟩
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
    {P : Ledger.Store → Prop} (hK : Ledger.Kept Ledger.Specs.account_keychain P) (hP : P S) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ (StepPostJ H J σ S fun _ S' => P S') :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep hP fun o ho => hK o ho _ arrs S hP

/-- A burned authorization witness stays burned (Invariants.account_keychain_witness_burned). -/
theorem call_witness_burned {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ x w, S.get (16, x, w) = 1 → S'.get (16, x, w) = 1) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep (fun _ _ h => h)
    fun o ho x w h => Invariants.account_keychain_witness_burned.2 o ho _ arrs S x w h

/-- Revocation is permanent: a revoked key stays revoked (Invariants.Keychain.revoked_once). -/
theorem call_revoked_once {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ x k, S.get (8, x, k) = 1 → S'.get (8, x, k) = 1) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep (fun _ _ h => h)
    fun o ho x k h => Invariants.Keychain.revoked_once o ho _ arrs S x k h

/-- A revoked key with no expiry never gets one back (Invariants.Keychain.revoked_dead). -/
theorem call_revoked_dead {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ x k, S.get (8, x, k) = 1 → S.get (6, x, k) = 0 → S'.get (6, x, k) = 0) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep (fun _ _ _ h => h)
    fun o ho x k h he => Invariants.Keychain.revoked_dead o ho _ arrs S x k h he

/-- A spending limit row's max stays a u128 (Invariants.Keychain.max_u128_row). -/
theorem call_max_u128 {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ l t, S.get (11, l, t) ≤ Invariants.Keychain.MAX128 →
        S'.get (11, l, t) ≤ Invariants.Keychain.MAX128) :=
  call_steps M F H J σ S arrs hA hz hI hR hJ hdep (fun _ _ h => h)
    fun o ho l t h => Invariants.Keychain.max_u128_row o ho _ arrs S l t h

/-- TEMPO-ACCOUNT-GRANT-AUTHORITY in gen0's code: a grant cell (key_sig_type, key_expiry,
key_revoked, key_admin, is_scoped, scope_target, witnesses) the call changed was changed by a caller
(argument 0) that passed ensure_admin_caller in the start store, at the caller's own row
(Invariants.Keychain.grant_authority). -/
theorem call_grant_authority {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (J : Journal H) (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hJ : H.Rel (J.undo σ.mem) S)
    (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ
      (StepPostJ H J σ S fun S S' => ∀ st ∈ Invariants.Keychain.grantSt, ∀ x y, S'.get (st, x, y) ≠ S.get (st, x, y) →
        Invariants.Keychain.AdminCaller S (argv σ.mem a.toNat 0) ∧ (st ≠ 14 → st ≠ 15 → x = argv σ.mem a.toNat 0)) := by
  refine call_steps M F H J σ S arrs hA hz hI hR hJ hdep (fun _ _ _ _ h => absurd rfl h) ?_
  intro o ho st hst x y hne
  obtain ⟨i, hi, rfl⟩ := List.getElem_of_mem ho
  obtain ⟨-, h1, h2⟩ := Invariants.Keychain.grant_authority i hi _ arrs S st x y hst hne
  exact ⟨h1, h2⟩

/-- A completed authorize_transfer's guarantees (Invariants.Keychain.xfer_ok) between S and the
store after, for the transaction's origin spending under the transaction's access key. -/
def XferOk (args : Nat → Nat) (s t : Ledger.Store) : Prop :=
  s.get (8, args 0, s.get (17, 0, 0)) = 0 ∧ s.get (6, args 0, s.get (17, 0, 0)) ≠ 0 ∧
    s.get (25, 0, 0) < s.get (6, args 0, s.get (17, 0, 0)) ∧
    (s.get (7, args 0, s.get (17, 0, 0)) = 1 →
      (s.get (12, args 1, args 2) = 0 → args 3 ≤ s.get (10, args 1, args 2) ∧
        t.get (10, args 1, args 2) = s.get (10, args 1, args 2) - args 3) ∧
      (s.get (12, args 1, args 2) ≠ 0 → s.get (25, 0, 0) < s.get (13, args 1, args 2) →
        args 3 ≤ s.get (10, args 1, args 2) ∧ s.get (10, args 1, args 2) ≠ Invariants.Keychain.MAX ∨
          s.get (10, args 1, args 2) = Invariants.Keychain.MAX ∧ args 3 = 0) ∧
      (s.get (12, args 1, args 2) ≠ 0 → s.get (13, args 1, args 2) ≤ s.get (25, 0, 0) →
        args 3 ≤ s.get (11, args 1, args 2)))

/-- A completed authorize_approve's guarantees (Invariants.Keychain.approve_ok). -/
def ApproveOk (args : Nat → Nat) (s t : Ledger.Store) : Prop :=
  s.get (8, args 0, s.get (17, 0, 0)) = 0 ∧ s.get (6, args 0, s.get (17, 0, 0)) ≠ 0 ∧
    s.get (25, 0, 0) < s.get (6, args 0, s.get (17, 0, 0)) ∧
    (s.get (7, args 0, s.get (17, 0, 0)) = 1 →
      (s.get (12, args 1, args 2) = 0 → args 4 - args 3 ≤ s.get (10, args 1, args 2) ∧
        t.get (10, args 1, args 2) = s.get (10, args 1, args 2) - (args 4 - args 3)) ∧
      (s.get (12, args 1, args 2) ≠ 0 → s.get (25, 0, 0) < s.get (13, args 1, args 2) →
        args 4 - args 3 ≤ s.get (10, args 1, args 2) ∧ s.get (10, args 1, args 2) ≠ Invariants.Keychain.MAX) ∧
      (s.get (12, args 1, args 2) ≠ 0 → s.get (13, args 1, args 2) ≤ s.get (25, 0, 0) →
        args 4 - args 3 ≤ s.get (11, args 1, args 2)))

/-- An op that is not a rollback op and returns 0 completed: memory holds the store it leaves. -/
theorem ok_of_ret_zero {E : Env} {O : Nat → Prop} {H : Host E O} {S : Ledger.Store}
    {r : Ledger.Outcome × Ledger.Store} {m : Mem} (hM : Matches H S r 0 m) : r.1 = .ok ∧ H.Rel m r.2 := by
  rcases r with ⟨_ | (n | _ | _ | _), S'⟩
  · exact ⟨rfl, hM.2⟩
  · exact absurd rfl (errCode_ne_zero hM.1)
  · exact ((by decide : (0 : Word) ≠ Gen0.LR_FAULT) hM).elim
  · exact ((by decide : (0 : Word) ≠ Gen0.LR_FAULT) hM).elim
  · exact hM.elim

/-- KEYCHAIN-SPEND-LIMIT and REVOKED/EXPIRED-KEY-SPENDS for transfers in gen0's code: when the
dispatcher runs authorize_transfer (op 13) for the transaction's origin under a nonzero access key
and returns 0, the key was unrevoked, authorized and unexpired, and the spend fit its limit; memory
holds the store after. -/
theorem call_xfer_ok {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    (hop : op.toNat = 13) (hk : S.get (17, 0, 0) ≠ 0) (ho : argv σ.mem a.toNat 0 = S.get (18, 0, 0)) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ (fun o τ => ∃ ret m c, o = .ok ret ∧
      τ = { σ with mem := m, carry := c } ∧ (ret = 0 → ∃ S', H.Rel m S' ∧ XferOk (argv σ.mem a.toNat) S S')) := by
  refine (call_refines M F H σ S arrs hA hz hI hR hdep).mono ?_
  intro o τ h
  simp only [CallPost, hop, op_authorize_transfer_eq] at h
  rw [if_neg (by decide)] at h
  obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
  refine ⟨ret, m, c, rfl, rfl, fun h0 => ?_⟩
  subst h0
  obtain ⟨hok, hR'⟩ := ok_of_ret_zero hM
  have hx : Invariants.Keychain.xfer = op_authorize_transfer := by
    have := op_authorize_transfer_eq
    simp only [List.getElem?_eq_getElem (by decide : 13 < Ledger.Specs.account_keychain.ops.length),
      Option.some.injEq] at this
    exact this
  rw [← hx] at hok hR'
  exact ⟨_, hR', Invariants.Keychain.xfer_ok _ arrs S hok hk ho⟩

/-- The same for approvals (authorize_approve, op 14) that raise an approval. -/
theorem call_approve_ok {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    (hop : op.toNat = 14) (hk : S.get (17, 0, 0) ≠ 0) (ho : argv σ.mem a.toNat 0 = S.get (18, 0, 0))
    (hi : argv σ.mem a.toNat 3 < argv σ.mem a.toNat 4) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ (fun o τ => ∃ ret m c, o = .ok ret ∧
      τ = { σ with mem := m, carry := c } ∧ (ret = 0 → ∃ S', H.Rel m S' ∧ ApproveOk (argv σ.mem a.toNat) S S')) := by
  refine (call_refines M F H σ S arrs hA hz hI hR hdep).mono ?_
  intro o τ h
  simp only [CallPost, hop, op_authorize_approve_eq] at h
  rw [if_neg (by decide)] at h
  obtain ⟨ret, m, c, rfl, rfl, hM⟩ := h
  refine ⟨ret, m, c, rfl, rfl, fun h0 => ?_⟩
  subst h0
  obtain ⟨hok, hR'⟩ := ok_of_ret_zero hM
  have hx : Invariants.Keychain.approve = op_authorize_approve := by
    have := op_authorize_approve_eq
    simp only [List.getElem?_eq_getElem (by decide : 14 < Ledger.Specs.account_keychain.ops.length),
      Option.some.injEq] at this
    exact this
  rw [← hx] at hok hR'
  exact ⟨_, hR', Invariants.Keychain.approve_ok _ arrs S hok hk ho hi⟩

/-- A revoked or expired key never spends: the dispatcher refuses (returns nonzero) a transfer by
the transaction's origin under a revoked access key or one at or past its expiry. -/
theorem call_xfer_refused {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    (hop : op.toNat = 13) (hk : S.get (17, 0, 0) ≠ 0) (ho : argv σ.mem a.toNat 0 = S.get (18, 0, 0))
    (hd : S.get (8, argv σ.mem a.toNat 0, S.get (17, 0, 0)) = 1 ∨
      S.get (6, argv σ.mem a.toNat 0, S.get (17, 0, 0)) ≤ S.get (25, 0, 0)) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ (fun o _ => ∃ ret, o = .ok ret ∧ ret ≠ 0) :=
  (call_xfer_ok M F H σ S arrs hA hz hI hR hdep hop hk ho).mono fun _ _ ⟨ret, _, _, ho', _, h⟩ =>
    ⟨ret, ho', fun h0 => by
      obtain ⟨_, _, h1, -, h3, -⟩ := h h0
      omega⟩

/-- The same for approvals that raise an approval. -/
theorem call_approve_refused {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    (hop : op.toNat = 14) (hk : S.get (17, 0, 0) ≠ 0) (ho : argv σ.mem a.toNat 0 = S.get (18, 0, 0))
    (hi : argv σ.mem a.toNat 3 < argv σ.mem a.toNat 4)
    (hd : S.get (8, argv σ.mem a.toNat 0, S.get (17, 0, 0)) = 1 ∨
      S.get (6, argv σ.mem a.toNat 0, S.get (17, 0, 0)) ≤ S.get (25, 0, 0)) :
    Wp E (.call "tlg_account_keychain_call" [op, a]) σ (fun o _ => ∃ ret, o = .ok ret ∧ ret ≠ 0) :=
  (call_approve_ok M F H σ S arrs hA hz hI hR hdep hop hk ho hi).mono fun _ _ ⟨ret, _, _, ho', _, h⟩ =>
    ⟨ret, ho', fun h0 => by
      obtain ⟨_, _, h1, -, h3, -⟩ := h h0
      omega⟩

end Gen0.AK

/-
  gen0's account_keychain burn_key_authorization_witness and revoke_key refine their ledger ops:
  both start with the admin block (Gen0/AK/Admin.lean), then check and write the key's cells.
-/
import Gen0.AK.Admin

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

/-! The ledger side after the admin check. -/

theorem burn_run_ok {args : Nat → Nat} {arrs : Nat → List Nat} {S : Ledger.Store} {A0 A1 : Nat}
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (h : AdminOK S A0) (hw : S.get (16, A0, A1) = 0) :
    Ledger.runOp Ledger.Specs.account_keychain op_burn_key_authorization_witness args arrs S =
      (.ok, S.set (16, A0, A1) 1) := by
  rw [runOp_admin_ok opbody_burn_key_authorization_witness _ _ _ (by rw [hx0]; exact h)]
  simp [Ledger.runOp, op_burn_key_authorization_witness, Ledger.execB, Ledger.execS, Ledger.assignStep,
    Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.AOp.apply, Ledger.Cmp.holds, u128_account_keychain,
    bind, Except.bind, hx0, hx1, hw]

theorem burn_run_rev {args : Nat → Nat} {arrs : Nat → List Nat} {S : Ledger.Store} {A0 A1 : Nat}
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (h : AdminOK S A0) (hw : S.get (16, A0, A1) ≠ 0) :
    Ledger.runOp Ledger.Specs.account_keychain op_burn_key_authorization_witness args arrs S =
      (.stop (.revert "KeyAuthorizationWitnessAlreadyBurned"), S) := by
  rw [runOp_admin_ok opbody_burn_key_authorization_witness _ _ _ (by rw [hx0]; exact h)]
  simp [Ledger.runOp, op_burn_key_authorization_witness, Ledger.execB, Ledger.execS, Ledger.assignStep,
    Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.AOp.apply, Ledger.Cmp.holds, u128_account_keychain,
    bind, Except.bind, hx0, hx1, hw]

theorem revoke_run_ok {args : Nat → Nat} {arrs : Nat → List Nat} {S : Ledger.Store} {A0 A1 : Nat}
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (h : AdminOK S A0) (he : S.get (6, A0, A1) ≠ 0) :
    Ledger.runOp Ledger.Specs.account_keychain op_revoke_key args arrs S =
      (.ok, ((((S.set (5, A0, A1) 0).set (6, A0, A1) 0).set (7, A0, A1) 0).set (8, A0, A1) 1).set (9, A0, A1) 0) := by
  rw [runOp_admin_ok opbody_revoke_key _ _ _ (by rw [hx0]; exact h)]
  simp [Ledger.runOp, op_revoke_key, Ledger.execB, Ledger.execS, Ledger.assignStep,
    Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.AOp.apply, Ledger.Cmp.holds, Ledger.upd,
    u128_account_keychain, bind, Except.bind, hx0, hx1, he]

theorem revoke_run_rev {args : Nat → Nat} {arrs : Nat → List Nat} {S : Ledger.Store} {A0 A1 : Nat}
    (hx0 : args 0 = A0) (hx1 : args 1 = A1) (h : AdminOK S A0) (he : S.get (6, A0, A1) = 0) :
    Ledger.runOp Ledger.Specs.account_keychain op_revoke_key args arrs S =
      (.stop (.revert "KeyNotFound"), S) := by
  rw [runOp_admin_ok opbody_revoke_key _ _ _ (by rw [hx0]; exact h)]
  simp [Ledger.runOp, op_revoke_key, Ledger.execB, Ledger.execS, Ledger.assignStep,
    Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.AOp.apply, Ledger.Cmp.holds, Ledger.upd,
    u128_account_keychain, bind, Except.bind, hx0, hx1, he]

/-! The code. -/

set_option maxHeartbeats 4000000 in
theorem burn_key_authorization_witness_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word}
    (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_burn_key_authorization_witness" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_burn_key_authorization_witness
        (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  apply sx_call F.burn_key_authorization_witness rfl (by omega)
  rw [body_burn_key_authorization_witness]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  clear hX1 hC1 hF1 hA0 hA1 hz hI
  apply sx_decl'; sx_red
  refine adminA_spec M H hA σ S m1 m1 _ _ A0 hR (Ag.refl _ _ _) z1 a01 hdep _ _ ?_ ?_
  · intro m' cr cv hR' _ hn
    exact admin_ret opbody_burn_key_authorization_witness hR' (by rw [hx0]; exact hn)
  intro m2 cr2 cv2 hR hG hadm
  simp only [restA_burn_key_authorization_witness, g0_tlg_account_keychain_burn_key_authorization_witness,
    List.drop, bst]
  repeat sx_step
  -- get(w + 1056, 16, a, a + 32)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m3 (M.wb + 1056) = S.get (16, A0, A1) := hW
  clear hF hW
  sx_step
  -- lr_bool(w + 1056)
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1056] at hW
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1056 := hW
  clear hF hW
  -- if lr_cmp(w + 1056, w) == 1
  sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, ag_z hG, z1]
  by_cases k1 : S.get (16, A0, A1) = 0
  case neg =>
    simp only [k1, ite_false, adm_cmp_one]
    repeat sx_step
    refine ⟨10, _, _, rfl, rfl, ?_⟩
    rw [burn_run_rev hx0 hx1 hadm k1]
    exact ⟨rfl, hR⟩
  simp only [k1, ite_true, adm_cmp_one]
  repeat sx_step
  -- lr_set(w + 1056, 1, 0, 0, 0)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1056 : W m5 (M.wb + 1056) = 1 := by simpa using hW
  clear hF hW
  sx_step
  -- put(16, a, a + 32, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    g0_norm_goal
    rw [hw, v1056]
    decide
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, v1056] at hR
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  rw [burn_run_ok hx0 hx1 hadm k1]
  exact ⟨rfl, hR⟩

set_option maxHeartbeats 4000000 in
theorem revoke_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_revoke_key" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_revoke_key (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  have hA' := hA
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA'
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  apply sx_call F.revoke_key rfl (by omega)
  rw [body_revoke_key]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  clear hX1 hC1 hF1 hA0 hA1 hz hI
  apply sx_decl'; sx_red
  refine adminA_spec M H hA σ S m1 m1 _ _ A0 hR (Ag.refl _ _ _) z1 a01 hdep _ _ ?_ ?_
  · intro m' cr cv hR' _ hn
    exact admin_ret opbody_revoke_key hR' (by rw [hx0]; exact hn)
  intro m2 cr2 cv2 hR hG hadm
  simp only [restA_revoke_key, g0_tlg_account_keychain_revoke_key, List.drop, bst]
  repeat sx_step
  -- pforget(6, a, a + 32)
  refine (H.pforget _ _ _ _ _ hR ?_).mono ?_
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  replace hG := Ag.keep hG hF
  clear hF
  sx_step
  -- get(w + 1056, 6, a, a + 32)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11] at hW
  replace hG := adm_ag hG hF (by decide)
  replace v1056 : W m4 (M.wb + 1056) = S.get (6, A0, A1) := hW
  clear hF hW
  sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m5, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1056] at hW
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v32 : W m5 (M.wb + 32) = S.get (6, A0, A1) := hW
  clear hF hW v1056
  repeat sx_step
  -- if lr_cmp(w + 32, w) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v32, ag_z hG, z1]
  by_cases k1 : S.get (6, A0, A1) = 0
  case pos =>
    simp only [k1, adm_cmp_one, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨11, _, _, rfl, rfl, ?_⟩
    rw [revoke_run_rev hx0 hx1 hadm k1]
    exact ⟨rfl, hR⟩
  simp only [k1, adm_cmp_one, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- put(5, a, a + 32, w)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    rw [hw, ag_z hG, z1]
    decide
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, ag_z hG, z1] at hR
  replace hG := Ag.keep hG hF
  clear hF
  sx_step
  -- put(6, a, a + 32, w)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    rw [hw, ag_z hG, z1]
    decide
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, ag_z hG, z1] at hR
  replace hG := Ag.keep hG hF
  clear hF
  sx_step
  -- put(7, a, a + 32, w)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    rw [hw, ag_z hG, z1]
    decide
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, ag_z hG, z1] at hR
  replace hG := Ag.keep hG hF
  clear hF
  sx_step
  -- lr_set(w + 1056, 1, 0, 0, 0)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m9, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := adm_rel H hR hF (by decide)
  replace hG := adm_agf hG hF (by decide)
  replace v1056 : W m9 (M.wb + 1056) = 1 := by simpa using hW
  clear hF hW
  sx_step
  -- put(8, a, a + 32, w + 1056)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    g0_norm_goal
    rw [hw, v1056]
    decide
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, v1056] at hR
  replace hG := Ag.keep hG hF
  clear hF
  sx_step
  -- put(9, a, a + 32, w)
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro _
    rw [hw, ag_z hG, z1]
    decide
  rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hF⟩
  g0_norm hR
  simp only [Post.bind_ok']
  rw [hw, ag_arg0 hG hj1, a01, ag_arg hG hj1 32 (by decide), a11, ag_z hG, z1] at hR
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  rw [revoke_run_ok hx0 hx1 hadm k1]
  exact ⟨rfl, hR⟩

end Gen0.AK

/-
  gen0's account_keychain spending ops (authorize_transfer, authorize_approve, refund_spending_limit)
  refine their ledger ops. No path reverts after a put, so they have the plain OpPost shape. The
  ledger side is the closed form of Gen0/AK/SpendRun.lean, rewritten one check at a time.
-/
import Gen0.AK.SpendRun

set_option linter.unusedSimpArgs false
set_option linter.deprecated false

namespace Gen0.AK
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

local notation "spM" => (115792089237316195423570985008687907853269984665640564039457584007913129639935 : Nat)

set_option maxHeartbeats 8000000 in
theorem authorize_transfer_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_authorize_transfer" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_authorize_transfer (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  generalize hA4 : W σ.mem (a.toNat + 128) = A4
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  have hx2 : argv σ.mem a.toNat 2 = A2 := by simp only [argv]; exact hA2
  have hx3 : argv σ.mem a.toNat 3 = A3 := by simp only [argv]; exact hA3
  have hx4 : argv σ.mem a.toNat 4 = A4 := by simp only [argv]; exact hA4
  generalize hTK : S.get (17, 0, 0) = TK
  generalize hTO : S.get (18, 0, 0) = TO
  generalize hREV : S.get (8, A0, TK) = REV
  generalize hEXP : S.get (6, A0, TK) = EXP
  generalize hBT : S.get (25, 0, 0) = BT
  generalize hENF : S.get (7, A0, TK) = ENF
  generalize hPER : S.get (12, A1, A2) = PER
  generalize hPEND : S.get (13, A1, A2) = PEND
  generalize hREM : S.get (10, A1, A2) = REM
  generalize hMX : S.get (11, A1, A2) = MX
  have hrun := tr_run (argv σ.mem a.toNat) arrs S A0 A1 A2 A3 A4 TK TO REV EXP BT ENF PER PEND REM MX
    hx0 hx1 hx2 hx3 hx4 hTK hTO hREV hEXP hBT hENF hPER hPEND hREM hMX
  simp only [sp_spend, sp_roll, sp_cur, sp_flat] at hrun
  generalize Ledger.runOp Ledger.Specs.account_keychain op_authorize_transfer (argv σ.mem a.toNat) arrs S = RES at hrun ⊢
  have hENF1 : ENF ≤ 1 := hENF ▸ H.bools _ _ hR 7 A0 TK (by decide)
  apply sx_call F.authorize_transfer rfl (by omega)
  simp only [g0_tlg_account_keychain_authorize_transfer]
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
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have a41 : W m1 (a.toNat + 128) = A4 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA4]
  clear hX1 hC1 hF1 hA0 hA1 hA2 hA3 hA4 hz hI hx0 hx1 hx2 hx3 hx4
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 17, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [z1, hTK] at hW
  replace hG := sp_ag hG hF (by decide)
  have v1056 : W m2 (M.wb + 1056) = TK := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, sp_z hG, z1]
  by_cases k1 : TK = 0
  · rw [if_neg (fun h => h k1)] at hrun
    simp only [cmpCode_ne_one, k1, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_pos k1] at hrun
  simp only [cmpCode_ne_one, k1, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_z hG, z1, hTO] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  have v1088 : W m2 (M.wb + 1088) = TO := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [sp_arg0 hG hj1, a01, v1088]
  by_cases k2 : A0 = TO
  case neg =>
    rw [if_neg k2] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k2, ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_pos k2] at hrun
  simp only [Gen0.FMN.rb_cmpCode_eq_one, k2, ite_true]
  repeat sx_step
  clear v1088
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m3, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hREV] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  have v1088 : W m3 (M.wb + 1088) = REV := hW
  clear hF hW
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1088] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  clear v1088
  have v1088 : W m4 (M.wb + 1088) = (if REV = 0 then 0 else 1) := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, sp_z hG, z1, sp_bool0]
  by_cases k3 : REV = 0
  case neg =>
    rw [if_neg k3] at hrun
    simp only [k3, ite_false, sp_w21]
    repeat sx_step
    refine ⟨6, _, _, rfl, rfl, ?_⟩
    exact sp_rev "KeyAlreadyRevoked" hrun rfl hR
  rw [if_pos k3] at hrun
  simp only [k3, ite_true, eq_self_iff_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hEXP] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  clear v1088
  have v1088 : W m5 (M.wb + 1088) = EXP := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, sp_z hG, z1]
  by_cases k4 : EXP = 0
  · rw [if_neg (fun h => h k4)] at hrun
    simp only [cmpCode_ne_one, k4, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨11, _, _, rfl, rfl, ?_⟩
    exact sp_rev "KeyNotFound" hrun rfl hR
  rw [if_pos k4] at hrun
  simp only [cmpCode_ne_one, k4, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m6, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_z hG, z1, hBT] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  clear v1088
  have v1088 : W m6 (M.wb + 1088) = BT := hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hEXP] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 := (sp_Wo hF (by decide) (by decide)).trans v1088
  have v1120 : W m7 (M.wb + 1120) = EXP := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases k5 : BT < EXP
  case neg =>
    rw [if_neg k5] at hrun
    simp only [sp_cmpCode_eq_zero, k5, ite_false]
    repeat sx_step
    refine ⟨12, _, _, rfl, rfl, ?_⟩
    exact sp_rev "KeyExpired" hrun rfl hR
  rw [if_pos k5] at hrun
  simp only [sp_cmpCode_eq_zero, k5, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hENF] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m8 (M.wb + 1088) = ENF := hW
  clear hF hW
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m9, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1088] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  replace v1120 := (sp_Wf hF (by decide)).trans v1120
  clear v1088
  have v1088 : W m9 (M.wb + 1088) = (if ENF = 0 then 0 else 1) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m10, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  clear v1120
  have v1120 : W m10 (M.wb + 1120) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120, sp_bool1]
  by_cases k6 : ENF = 0
  · rw [if_neg (by omega : ¬ ENF = 1)] at hrun
    simp only [k6, ite_true, sp_w01, ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  have k6' : ENF = 1 := by omega
  rw [if_pos k6'] at hrun
  simp only [k6, ite_false, ite_true, eq_self_iff_true]
  repeat sx_step
  clear v1056 v1088 v1120
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m11, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hPER] at hW
  replace hG := sp_ag hG hF (by decide)
  have v1088 : W m11 (M.wb + 1088) = PER := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, sp_z hG, z1]
  by_cases k7 : PER = 0
  · rw [if_neg (fun h => h k7)] at hrun
    simp only [cmpCode_ne_one, k7, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m12, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
    replace hG := sp_ag hG hF (by decide)
    clear v1088
    have v1088 : W m12 (M.wb + 1088) = REM := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [sp_arg hG hj1 96 (by decide), a31, v1088]
    by_cases k8 : A3 ≤ REM
    case neg =>
      rw [if_neg k8] at hrun
      simp only [cmpCode_ne_two, k8, ite_false]
      repeat sx_step
      refine ⟨14, _, _, rfl, rfl, ?_⟩
      exact sp_rev "SpendingLimitExceeded" hrun rfl hR
    rw [if_pos k8] at hrun
    simp only [cmpCode_ne_two, k8, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
    replace hG := sp_ag hG hF (by decide)
    clear v1088
    have v1088 : W m13 (M.wb + 1088) = REM := hW
    clear hF hW
    repeat sx_step
    have hlt : REM < 2 ^ 256 := by rw [← v1088]; exact W_lt _ _
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m14, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    try rw [hw]
    rw [v1088, sp_arg hG hj1 96 (by decide), a31] at hW
    rw [v1088, sp_arg hG hj1 96 (by decide), a31]
    simp only [Nat.not_lt.mpr k8, decide_false]
    rw [sub_mod_of_le hlt k8] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    have v1120 : W m14 (M.wb + 1120) = REM - A3 := hW
    clear hF hW hlt
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m15, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v1120] at hR
    replace hG := Ag.keep hG hF
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    clear hF
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_pos k7] at hrun
  simp only [cmpCode_ne_one, k7, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m16, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_z hG, z1, hBT] at hW
  replace hG := sp_ag hG hF (by decide)
  clear v1088
  have v1088 : W m16 (M.wb + 1088) = BT := hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m17, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hPEND] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1088 := (sp_Wo hF (by decide) (by decide)).trans v1088
  have v1120 : W m17 (M.wb + 1120) = PEND := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases k8 : PEND ≤ BT
  · rw [if_pos k8] at hrun
    simp only [cmpCode_ne_zero, k8, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m18, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_z hG, z1, hBT] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    clear v1088
    have v1088 : W m18 (M.wb + 1088) = BT := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [sp_arg hG hj1 128 (by decide), a41, v1088]
    by_cases k9 : BT < A4
    case neg =>
      rw [if_neg k9] at hrun
      simp only [Gen0.FMN.rb_cmpCode_eq_two, k9, ite_false]
      repeat sx_step
      refine ⟨13, _, _, rfl, rfl, ?_⟩
      exact sp_rev "WitnessMismatch" hrun rfl hR
    rw [if_pos k9] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_two, k9, ite_true]
    repeat sx_step
    have k9' : BT ≤ A4 := Nat.le_of_lt k9
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m19, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_z hG, z1, hBT] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    clear v1088
    have v1088 : W m19 (M.wb + 1088) = BT := hW
    clear hF hW
    repeat sx_step
    have hlt : A4 < 2 ^ 256 := by rw [← a41]; exact W_lt _ _
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m20, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    try rw [hw]
    rw [sp_arg hG hj1 128 (by decide), a41, v1088] at hW
    rw [sp_arg hG hj1 128 (by decide), a41, v1088]
    simp only [Nat.not_lt.mpr k9', decide_false]
    rw [sub_mod_of_le hlt k9'] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    clear v1120
    have v1120 : W m20 (M.wb + 1120) = A4 - BT := hW
    clear hF hW hlt
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m21, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hPER] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v1088 := (sp_Wo hF (by decide) (by decide)).trans v1088
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    have v1152 : W m21 (M.wb + 1152) = PER := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1120, v1152]
    by_cases k10 : A4 - BT ≤ PER
    case neg =>
      rw [if_neg k10] at hrun
      simp only [cmpCode_ne_two, k10, ite_false]
      repeat sx_step
      refine ⟨13, _, _, rfl, rfl, ?_⟩
      exact sp_rev "WitnessMismatch" hrun rfl hR
    rw [if_pos k10] at hrun
    simp only [cmpCode_ne_two, k10, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m22, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hMX] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    replace v1152 := (sp_Wo hF (by decide) (by decide)).trans v1152
    clear v1088
    have v1088 : W m22 (M.wb + 1088) = MX := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [sp_arg hG hj1 96 (by decide), a31, v1088]
    by_cases k11 : A3 ≤ MX
    case neg =>
      rw [if_neg k11] at hrun
      simp only [cmpCode_ne_two, k11, ite_false]
      repeat sx_step
      refine ⟨14, _, _, rfl, rfl, ?_⟩
      exact sp_rev "SpendingLimitExceeded" hrun rfl hR
    rw [if_pos k11] at hrun
    simp only [cmpCode_ne_two, k11, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hMX] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    replace v1152 := (sp_Wo hF (by decide) (by decide)).trans v1152
    clear v1088
    have v1088 : W m23 (M.wb + 1088) = MX := hW
    clear hF hW
    repeat sx_step
    have hlt : MX < 2 ^ 256 := by rw [← v1088]; exact W_lt _ _
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m24, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    try rw [hw]
    rw [v1088, sp_arg hG hj1 96 (by decide), a31] at hW
    rw [v1088, sp_arg hG hj1 96 (by decide), a31]
    simp only [Nat.not_lt.mpr k11, decide_false]
    rw [sub_mod_of_le hlt k11] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    replace v1152 := (sp_Wf hF (by decide)).trans v1152
    clear v1120
    have v1120 : W m24 (M.wb + 1120) = MX - A3 := hW
    clear hF hW hlt
    repeat sx_step
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m25, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    rw [v1120] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    replace v1120 := (sp_Wf hF (by decide)).trans v1120
    replace v1152 := (sp_Wf hF (by decide)).trans v1152
    have v32 : W m25 (M.wb + 32) = MX - A3 := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v32, sp_z hG, z1]
    by_cases k12 : MX - A3 = 0
    · rw [if_pos k12] at hrun
      simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_true, eq_self_iff_true]
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, m26, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := sp_rel H hR hF (by decide)
      replace hG := sp_agf hG hF (by decide)
      replace v32 := (sp_Wf hF (by decide)).trans v32
      replace v1120 := (sp_Wf hF (by decide)).trans v1120
      replace v1152 := (sp_Wf hF (by decide)).trans v1152
      clear v1088
      have v1088 : W m26 (M.wb + 1088) = spM := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · ak_side
      · intro h; exact absurd h (by decide)
      rintro o τ ⟨⟨r, rfl⟩, m27, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      try rw [hw] at hR
      rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v1088] at hR
      replace hG := Ag.keep hG hF
      replace v32 := (sp_Wk hF (by decide)).trans v32
      replace v1088 := (sp_Wk hF (by decide)).trans v1088
      replace v1120 := (sp_Wk hF (by decide)).trans v1120
      replace v1152 := (sp_Wk hF (by decide)).trans v1152
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · ak_side
      · intro h; exact absurd h (by decide)
      rintro o τ ⟨⟨r, rfl⟩, m28, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      try rw [hw] at hR
      rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, sp_arg hG hj1 128 (by decide), a41] at hR
      replace hG := Ag.keep hG hF
      replace v32 := (sp_Wk hF (by decide)).trans v32
      replace v1088 := (sp_Wk hF (by decide)).trans v1088
      replace v1120 := (sp_Wk hF (by decide)).trans v1120
      replace v1152 := (sp_Wk hF (by decide)).trans v1152
      clear hF
      repeat sx_step
      refine ⟨0, _, _, rfl, rfl, ?_⟩
      exact sp_ok hrun hR
    rw [if_neg k12] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_false]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m29, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v32] at hR
    replace hG := Ag.keep hG hF
    replace v32 := (sp_Wk hF (by decide)).trans v32
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    replace v1152 := (sp_Wk hF (by decide)).trans v1152
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m30, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, sp_arg hG hj1 128 (by decide), a41] at hR
    replace hG := Ag.keep hG hF
    replace v32 := (sp_Wk hF (by decide)).trans v32
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    replace v1152 := (sp_Wk hF (by decide)).trans v1152
    clear hF
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_neg k8] at hrun
  simp only [cmpCode_ne_zero, k8, ite_false]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m31, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m31 (M.wb + 1088) = REM := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m32, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  clear v1120
  have v1120 : W m32 (M.wb + 1120) = spM := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases k9 : REM = spM
  · rw [if_pos k9] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k9, ite_true, eq_self_iff_true]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [sp_arg hG hj1 96 (by decide), a31, sp_z hG, z1]
    by_cases k10 : A3 = 0
    case neg =>
      rw [if_neg k10] at hrun
      simp only [Gen0.FMN.rb_cmpCode_eq_one, k10, ite_false]
      repeat sx_step
      refine ⟨14, _, _, rfl, rfl, ?_⟩
      exact sp_rev "SpendingLimitExceeded" hrun rfl hR
    rw [if_pos k10] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k10, ite_true, eq_self_iff_true]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_neg k9] at hrun
  simp only [Gen0.FMN.rb_cmpCode_eq_one, k9, ite_false]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m33, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m33 (M.wb + 1088) = REM := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [sp_arg hG hj1 96 (by decide), a31, v1088]
  by_cases k10 : A3 ≤ REM
  case neg =>
    rw [if_neg k10] at hrun
    simp only [cmpCode_ne_two, k10, ite_false]
    repeat sx_step
    refine ⟨14, _, _, rfl, rfl, ?_⟩
    exact sp_rev "SpendingLimitExceeded" hrun rfl hR
  rw [if_pos k10] at hrun
  simp only [cmpCode_ne_two, k10, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m34, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m34 (M.wb + 1088) = REM := hW
  clear hF hW
  repeat sx_step
  have hlt : REM < 2 ^ 256 := by rw [← v1088]; exact W_lt _ _
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m35, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v1088, sp_arg hG hj1 96 (by decide), a31] at hW
  rw [v1088, sp_arg hG hj1 96 (by decide), a31]
  simp only [Nat.not_lt.mpr k10, decide_false]
  rw [sub_mod_of_le hlt k10] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  clear v1120
  have v1120 : W m35 (M.wb + 1120) = REM - A3 := hW
  clear hF hW hlt
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m36, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1120] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  replace v1120 := (sp_Wf hF (by decide)).trans v1120
  have v64 : W m36 (M.wb + 64) = REM - A3 := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v64, sp_z hG, z1]
  by_cases k12 : REM - A3 = 0
  · rw [if_pos k12] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_true, eq_self_iff_true]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m37, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v64 := (sp_Wf hF (by decide)).trans v64
    replace v1120 := (sp_Wf hF (by decide)).trans v1120
    clear v1088
    have v1088 : W m37 (M.wb + 1088) = spM := by simpa using hW
    clear hF hW
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m38, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v1088] at hR
    replace hG := Ag.keep hG hF
    replace v64 := (sp_Wk hF (by decide)).trans v64
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    clear hF
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_neg k12] at hrun
  simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_false]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro h; exact absurd h (by decide)
  rintro o τ ⟨⟨r, rfl⟩, m39, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  try rw [hw] at hR
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v64] at hR
  replace hG := Ag.keep hG hF
  replace v64 := (sp_Wk hF (by decide)).trans v64
  replace v1088 := (sp_Wk hF (by decide)).trans v1088
  replace v1120 := (sp_Wk hF (by decide)).trans v1120
  clear hF
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  exact sp_ok hrun hR

set_option maxHeartbeats 8000000 in
theorem authorize_approve_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_authorize_approve" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_authorize_approve (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  generalize hA4 : W σ.mem (a.toNat + 128) = A4
  generalize hA5 : W σ.mem (a.toNat + 160) = A5
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  have hx2 : argv σ.mem a.toNat 2 = A2 := by simp only [argv]; exact hA2
  have hx3 : argv σ.mem a.toNat 3 = A3 := by simp only [argv]; exact hA3
  have hx4 : argv σ.mem a.toNat 4 = A4 := by simp only [argv]; exact hA4
  have hx5 : argv σ.mem a.toNat 5 = A5 := by simp only [argv]; exact hA5
  generalize hTK : S.get (17, 0, 0) = TK
  generalize hTO : S.get (18, 0, 0) = TO
  generalize hREV : S.get (8, A0, TK) = REV
  generalize hEXP : S.get (6, A0, TK) = EXP
  generalize hBT : S.get (25, 0, 0) = BT
  generalize hENF : S.get (7, A0, TK) = ENF
  generalize hPER : S.get (12, A1, A2) = PER
  generalize hPEND : S.get (13, A1, A2) = PEND
  generalize hREM : S.get (10, A1, A2) = REM
  generalize hMX : S.get (11, A1, A2) = MX
  have hrun := ap_run (argv σ.mem a.toNat) arrs S A0 A1 A2 A3 A4 A5 TK TO REV EXP BT ENF PER PEND REM MX
    hx0 hx1 hx2 hx3 hx4 hx5 hTK hTO hREV hEXP hBT hENF hPER hPEND hREM hMX
  simp only [sp_spend, sp_roll, sp_cur, sp_flat] at hrun
  generalize Ledger.runOp Ledger.Specs.account_keychain op_authorize_approve (argv σ.mem a.toNat) arrs S = RES at hrun ⊢
  have hENF1 : ENF ≤ 1 := hENF ▸ H.bools _ _ hR 7 A0 TK (by decide)
  apply sx_call F.authorize_approve rfl (by omega)
  simp only [g0_tlg_account_keychain_authorize_approve]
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
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have a41 : W m1 (a.toNat + 128) = A4 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA4]
  have a51 : W m1 (a.toNat + 160) = A5 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA5]
  clear hX1 hC1 hF1 hA0 hA1 hA2 hA3 hA4 hA5 hz hI hx0 hx1 hx2 hx3 hx4 hx5
  have hG := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, 17, w, w)
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [z1, hTK] at hW
  replace hG := sp_ag hG hF (by decide)
  have v1056 : W m2 (M.wb + 1056) = TK := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1056, sp_z hG, z1]
  by_cases k1 : TK = 0
  · rw [if_neg (fun h => h k1)] at hrun
    simp only [cmpCode_ne_one, k1, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_pos k1] at hrun
  simp only [cmpCode_ne_one, k1, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_z hG, z1, hTO] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  have v1088 : W m2 (M.wb + 1088) = TO := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [sp_arg0 hG hj1, a01, v1088]
  by_cases k2 : A0 = TO
  case neg =>
    rw [if_neg k2] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k2, ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_pos k2] at hrun
  simp only [Gen0.FMN.rb_cmpCode_eq_one, k2, ite_true]
  repeat sx_step
  clear v1088
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [sp_arg hG hj1 128 (by decide), a41, sp_arg hG hj1 96 (by decide), a31]
  by_cases k2' : A3 < A4
  case neg =>
    rw [if_neg k2'] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_two, k2', ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_pos k2'] at hrun
  simp only [Gen0.FMN.rb_cmpCode_eq_two, k2', ite_true]
  repeat sx_step
  have k2le : A3 ≤ A4 := Nat.le_of_lt k2'
  have hlt : A4 < 2 ^ 256 := by rw [← a41]; exact W_lt _ _
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [sp_arg hG hj1 128 (by decide), a41, sp_arg hG hj1 96 (by decide), a31] at hW
  rw [sp_arg hG hj1 128 (by decide), a41, sp_arg hG hj1 96 (by decide), a31]
  simp only [Nat.not_lt.mpr k2le, decide_false]
  rw [sub_mod_of_le hlt k2le] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  have v1088 : W m3 (M.wb + 1088) = A4 - A3 := hW
  clear hF hW hlt
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m4, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1088] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  have v32 : W m4 (M.wb + 32) = A4 - A3 := hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m5, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hREV] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  clear v1088
  have v1088 : W m5 (M.wb + 1088) = REV := hW
  clear hF hW
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m6, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1088] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v32 := (sp_Wf hF (by decide)).trans v32
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  clear v1088
  have v1088 : W m6 (M.wb + 1088) = (if REV = 0 then 0 else 1) := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, sp_z hG, z1, sp_bool0]
  by_cases k3 : REV = 0
  case neg =>
    rw [if_neg k3] at hrun
    simp only [k3, ite_false, sp_w21]
    repeat sx_step
    refine ⟨6, _, _, rfl, rfl, ?_⟩
    exact sp_rev "KeyAlreadyRevoked" hrun rfl hR
  rw [if_pos k3] at hrun
  simp only [k3, ite_true, eq_self_iff_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m7, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hEXP] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  clear v1088
  have v1088 : W m7 (M.wb + 1088) = EXP := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, sp_z hG, z1]
  by_cases k4 : EXP = 0
  · rw [if_neg (fun h => h k4)] at hrun
    simp only [cmpCode_ne_one, k4, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨11, _, _, rfl, rfl, ?_⟩
    exact sp_rev "KeyNotFound" hrun rfl hR
  rw [if_pos k4] at hrun
  simp only [cmpCode_ne_one, k4, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m8, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_z hG, z1, hBT] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  clear v1088
  have v1088 : W m8 (M.wb + 1088) = BT := hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m9, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hEXP] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  replace v1088 := (sp_Wo hF (by decide) (by decide)).trans v1088
  have v1120 : W m9 (M.wb + 1120) = EXP := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases k5 : BT < EXP
  case neg =>
    rw [if_neg k5] at hrun
    simp only [sp_cmpCode_eq_zero, k5, ite_false]
    repeat sx_step
    refine ⟨12, _, _, rfl, rfl, ?_⟩
    exact sp_rev "KeyExpired" hrun rfl hR
  rw [if_pos k5] at hrun
  simp only [sp_cmpCode_eq_zero, k5, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m10, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg0 hG hj1, a01, v1056, hENF] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1056 := (sp_Wo hF (by decide) (by decide)).trans v1056
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m10 (M.wb + 1088) = ENF := hW
  clear hF hW
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m11, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1088] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v32 := (sp_Wf hF (by decide)).trans v32
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  replace v1120 := (sp_Wf hF (by decide)).trans v1120
  clear v1088
  have v1088 : W m11 (M.wb + 1088) = (if ENF = 0 then 0 else 1) := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m12, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v32 := (sp_Wf hF (by decide)).trans v32
  replace v1056 := (sp_Wf hF (by decide)).trans v1056
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  clear v1120
  have v1120 : W m12 (M.wb + 1120) = 1 := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120, sp_bool1]
  by_cases k6 : ENF = 0
  · rw [if_neg (by omega : ¬ ENF = 1)] at hrun
    simp only [k6, ite_true, sp_w01, ite_false]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  have k6' : ENF = 1 := by omega
  rw [if_pos k6'] at hrun
  simp only [k6, ite_false, ite_true, eq_self_iff_true]
  repeat sx_step
  clear v1056 v1088 v1120
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m13, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hPER] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  have v1088 : W m13 (M.wb + 1088) = PER := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, sp_z hG, z1]
  by_cases k7 : PER = 0
  · rw [if_neg (fun h => h k7)] at hrun
    simp only [cmpCode_ne_one, k7, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m14, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
    clear v1088
    have v1088 : W m14 (M.wb + 1088) = REM := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v32, v1088]
    by_cases k8 : (A4 - A3) ≤ REM
    case neg =>
      rw [if_neg k8] at hrun
      simp only [cmpCode_ne_two, k8, ite_false]
      repeat sx_step
      refine ⟨14, _, _, rfl, rfl, ?_⟩
      exact sp_rev "SpendingLimitExceeded" hrun rfl hR
    rw [if_pos k8] at hrun
    simp only [cmpCode_ne_two, k8, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m15, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
    clear v1088
    have v1088 : W m15 (M.wb + 1088) = REM := hW
    clear hF hW
    repeat sx_step
    have hlt : REM < 2 ^ 256 := by rw [← v1088]; exact W_lt _ _
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m16, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    try rw [hw]
    rw [v1088, v32] at hW
    rw [v1088, v32]
    simp only [Nat.not_lt.mpr k8, decide_false]
    rw [sub_mod_of_le hlt k8] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v32 := (sp_Wf hF (by decide)).trans v32
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    have v1120 : W m16 (M.wb + 1120) = REM - (A4 - A3) := hW
    clear hF hW hlt
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m17, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v1120] at hR
    replace hG := Ag.keep hG hF
    replace v32 := (sp_Wk hF (by decide)).trans v32
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    clear hF
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_pos k7] at hrun
  simp only [cmpCode_ne_one, k7, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m18, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_z hG, z1, hBT] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  clear v1088
  have v1088 : W m18 (M.wb + 1088) = BT := hW
  clear hF hW
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m19, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hPEND] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1088 := (sp_Wo hF (by decide) (by decide)).trans v1088
  have v1120 : W m19 (M.wb + 1120) = PEND := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases k8 : PEND ≤ BT
  · rw [if_pos k8] at hrun
    simp only [cmpCode_ne_zero, k8, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m20, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_z hG, z1, hBT] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    clear v1088
    have v1088 : W m20 (M.wb + 1088) = BT := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [sp_arg hG hj1 160 (by decide), a51, v1088]
    by_cases k9 : BT < A5
    case neg =>
      rw [if_neg k9] at hrun
      simp only [Gen0.FMN.rb_cmpCode_eq_two, k9, ite_false]
      repeat sx_step
      refine ⟨13, _, _, rfl, rfl, ?_⟩
      exact sp_rev "WitnessMismatch" hrun rfl hR
    rw [if_pos k9] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_two, k9, ite_true]
    repeat sx_step
    have k9' : BT ≤ A5 := Nat.le_of_lt k9
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m21, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_z hG, z1, hBT] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    clear v1088
    have v1088 : W m21 (M.wb + 1088) = BT := hW
    clear hF hW
    repeat sx_step
    have hlt : A5 < 2 ^ 256 := by rw [← a51]; exact W_lt _ _
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m22, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    try rw [hw]
    rw [sp_arg hG hj1 160 (by decide), a51, v1088] at hW
    rw [sp_arg hG hj1 160 (by decide), a51, v1088]
    simp only [Nat.not_lt.mpr k9', decide_false]
    rw [sub_mod_of_le hlt k9'] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v32 := (sp_Wf hF (by decide)).trans v32
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    clear v1120
    have v1120 : W m22 (M.wb + 1120) = A5 - BT := hW
    clear hF hW hlt
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m23, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hPER] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
    replace v1088 := (sp_Wo hF (by decide) (by decide)).trans v1088
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    have v1152 : W m23 (M.wb + 1152) = PER := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v1120, v1152]
    by_cases k10 : A5 - BT ≤ PER
    case neg =>
      rw [if_neg k10] at hrun
      simp only [cmpCode_ne_two, k10, ite_false]
      repeat sx_step
      refine ⟨13, _, _, rfl, rfl, ?_⟩
      exact sp_rev "WitnessMismatch" hrun rfl hR
    rw [if_pos k10] at hrun
    simp only [cmpCode_ne_two, k10, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m24, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hMX] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    replace v1152 := (sp_Wo hF (by decide) (by decide)).trans v1152
    clear v1088
    have v1088 : W m24 (M.wb + 1088) = MX := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v32, v1088]
    by_cases k11 : (A4 - A3) ≤ MX
    case neg =>
      rw [if_neg k11] at hrun
      simp only [cmpCode_ne_two, k11, ite_false]
      repeat sx_step
      refine ⟨14, _, _, rfl, rfl, ?_⟩
      exact sp_rev "SpendingLimitExceeded" hrun rfl hR
    rw [if_pos k11] at hrun
    simp only [cmpCode_ne_two, k11, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m25, _, rfl, hR, hW, hF⟩
    g0_norm hW
    g0_norm hF
    simp only [Post.bind_ok']
    rw [hw] at hW hF
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hMX] at hW
    replace hG := sp_ag hG hF (by decide)
    replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
    replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
    replace v1152 := (sp_Wo hF (by decide) (by decide)).trans v1152
    clear v1088
    have v1088 : W m25 (M.wb + 1088) = MX := hW
    clear hF hW
    repeat sx_step
    have hlt : MX < 2 ^ 256 := by rw [← v1088]; exact W_lt _ _
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m26, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    g0_norm_goal
    rw [hw] at hW hF
    try rw [hw]
    rw [v1088, v32] at hW
    rw [v1088, v32]
    simp only [Nat.not_lt.mpr k11, decide_false]
    rw [sub_mod_of_le hlt k11] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v32 := (sp_Wf hF (by decide)).trans v32
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    replace v1152 := (sp_Wf hF (by decide)).trans v1152
    clear v1120
    have v1120 : W m26 (M.wb + 1120) = MX - (A4 - A3) := hW
    clear hF hW hlt
    repeat sx_step
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m27, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    rw [v1120] at hW
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v32 := (sp_Wf hF (by decide)).trans v32
    replace v1088 := (sp_Wf hF (by decide)).trans v1088
    replace v1120 := (sp_Wf hF (by decide)).trans v1120
    replace v1152 := (sp_Wf hF (by decide)).trans v1152
    have v64 : W m27 (M.wb + 64) = MX - (A4 - A3) := hW
    clear hF hW
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v64, sp_z hG, z1]
    by_cases k12 : MX - (A4 - A3) = 0
    · rw [if_pos k12] at hrun
      simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_true, eq_self_iff_true]
      repeat sx_step
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, m28, _, rfl, hW, hF⟩
      simp only [Post.bind_ok']
      g0_norm hW
      g0_norm hF
      rw [hw] at hW hF
      replace hR := sp_rel H hR hF (by decide)
      replace hG := sp_agf hG hF (by decide)
      replace v32 := (sp_Wf hF (by decide)).trans v32
      replace v64 := (sp_Wf hF (by decide)).trans v64
      replace v1120 := (sp_Wf hF (by decide)).trans v1120
      replace v1152 := (sp_Wf hF (by decide)).trans v1152
      clear v1088
      have v1088 : W m28 (M.wb + 1088) = spM := by simpa using hW
      clear hF hW
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · ak_side
      · intro h; exact absurd h (by decide)
      rintro o τ ⟨⟨r, rfl⟩, m29, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      try rw [hw] at hR
      rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v1088] at hR
      replace hG := Ag.keep hG hF
      replace v32 := (sp_Wk hF (by decide)).trans v32
      replace v64 := (sp_Wk hF (by decide)).trans v64
      replace v1088 := (sp_Wk hF (by decide)).trans v1088
      replace v1120 := (sp_Wk hF (by decide)).trans v1120
      replace v1152 := (sp_Wk hF (by decide)).trans v1152
      clear hF
      repeat sx_step
      refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
      · ak_side
      · intro h; exact absurd h (by decide)
      rintro o τ ⟨⟨r, rfl⟩, m30, _, rfl, hR, hF⟩
      simp only [Post.bind_ok']
      g0_norm hR
      try rw [hw] at hR
      rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, sp_arg hG hj1 160 (by decide), a51] at hR
      replace hG := Ag.keep hG hF
      replace v32 := (sp_Wk hF (by decide)).trans v32
      replace v64 := (sp_Wk hF (by decide)).trans v64
      replace v1088 := (sp_Wk hF (by decide)).trans v1088
      replace v1120 := (sp_Wk hF (by decide)).trans v1120
      replace v1152 := (sp_Wk hF (by decide)).trans v1152
      clear hF
      repeat sx_step
      refine ⟨0, _, _, rfl, rfl, ?_⟩
      exact sp_ok hrun hR
    rw [if_neg k12] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_false]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m31, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v64] at hR
    replace hG := Ag.keep hG hF
    replace v32 := (sp_Wk hF (by decide)).trans v32
    replace v64 := (sp_Wk hF (by decide)).trans v64
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    replace v1152 := (sp_Wk hF (by decide)).trans v1152
    clear hF
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m32, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, sp_arg hG hj1 160 (by decide), a51] at hR
    replace hG := Ag.keep hG hF
    replace v32 := (sp_Wk hF (by decide)).trans v32
    replace v64 := (sp_Wk hF (by decide)).trans v64
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    replace v1152 := (sp_Wk hF (by decide)).trans v1152
    clear hF
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_neg k8] at hrun
  simp only [cmpCode_ne_zero, k8, ite_false]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m33, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m33 (M.wb + 1088) = REM := hW
  clear hF hW
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m34, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v32 := (sp_Wf hF (by decide)).trans v32
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  clear v1120
  have v1120 : W m34 (M.wb + 1120) = spM := by simpa using hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v1088, v1120]
  by_cases k9 : REM = spM
  · rw [if_pos k9] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k9, ite_true, eq_self_iff_true]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    try rw [hw]
    rw [v32, sp_z hG, z1]
    by_cases k10 : (A4 - A3) = 0
    case neg =>
      rw [if_neg k10] at hrun
      simp only [Gen0.FMN.rb_cmpCode_eq_one, k10, ite_false]
      repeat sx_step
      refine ⟨14, _, _, rfl, rfl, ?_⟩
      exact sp_rev "SpendingLimitExceeded" hrun rfl hR
    rw [if_pos k10] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k10, ite_true, eq_self_iff_true]
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_neg k9] at hrun
  simp only [Gen0.FMN.rb_cmpCode_eq_one, k9, ite_false]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m35, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m35 (M.wb + 1088) = REM := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v32, v1088]
  by_cases k10 : (A4 - A3) ≤ REM
  case neg =>
    rw [if_neg k10] at hrun
    simp only [cmpCode_ne_two, k10, ite_false]
    repeat sx_step
    refine ⟨14, _, _, rfl, rfl, ?_⟩
    exact sp_rev "SpendingLimitExceeded" hrun rfl hR
  rw [if_pos k10] at hrun
  simp only [cmpCode_ne_two, k10, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m36, _, rfl, hR, hW, hF⟩
  g0_norm hW
  g0_norm hF
  simp only [Post.bind_ok']
  rw [hw] at hW hF
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, hREM] at hW
  replace hG := sp_ag hG hF (by decide)
  replace v32 := (sp_Wo hF (by decide) (by decide)).trans v32
  replace v1120 := (sp_Wo hF (by decide) (by decide)).trans v1120
  clear v1088
  have v1088 : W m36 (M.wb + 1088) = REM := hW
  clear hF hW
  repeat sx_step
  have hlt : REM < 2 ^ 256 := by rw [← v1088]; exact W_lt _ _
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m37, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  g0_norm_goal
  rw [hw] at hW hF
  try rw [hw]
  rw [v1088, v32] at hW
  rw [v1088, v32]
  simp only [Nat.not_lt.mpr k10, decide_false]
  rw [sub_mod_of_le hlt k10] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v32 := (sp_Wf hF (by decide)).trans v32
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  clear v1120
  have v1120 : W m37 (M.wb + 1120) = REM - (A4 - A3) := hW
  clear hF hW hlt
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m38, _, rfl, hW, hF⟩
  simp only [Post.bind_ok']
  g0_norm hW
  g0_norm hF
  rw [hw] at hW hF
  rw [v1120] at hW
  replace hR := sp_rel H hR hF (by decide)
  replace hG := sp_agf hG hF (by decide)
  replace v32 := (sp_Wf hF (by decide)).trans v32
  replace v1088 := (sp_Wf hF (by decide)).trans v1088
  replace v1120 := (sp_Wf hF (by decide)).trans v1120
  have v96 : W m38 (M.wb + 96) = REM - (A4 - A3) := hW
  clear hF hW
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  try rw [hw]
  rw [v96, sp_z hG, z1]
  by_cases k12 : REM - (A4 - A3) = 0
  · rw [if_pos k12] at hrun
    simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_true, eq_self_iff_true]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m39, _, rfl, hW, hF⟩
    simp only [Post.bind_ok']
    g0_norm hW
    g0_norm hF
    rw [hw] at hW hF
    replace hR := sp_rel H hR hF (by decide)
    replace hG := sp_agf hG hF (by decide)
    replace v32 := (sp_Wf hF (by decide)).trans v32
    replace v96 := (sp_Wf hF (by decide)).trans v96
    replace v1120 := (sp_Wf hF (by decide)).trans v1120
    clear v1088
    have v1088 : W m39 (M.wb + 1088) = spM := by simpa using hW
    clear hF hW
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
    · ak_side
    · intro h; exact absurd h (by decide)
    rintro o τ ⟨⟨r, rfl⟩, m40, _, rfl, hR, hF⟩
    simp only [Post.bind_ok']
    g0_norm hR
    try rw [hw] at hR
    rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v1088] at hR
    replace hG := Ag.keep hG hF
    replace v32 := (sp_Wk hF (by decide)).trans v32
    replace v96 := (sp_Wk hF (by decide)).trans v96
    replace v1088 := (sp_Wk hF (by decide)).trans v1088
    replace v1120 := (sp_Wk hF (by decide)).trans v1120
    clear hF
    repeat sx_step
    refine ⟨0, _, _, rfl, rfl, ?_⟩
    exact sp_ok hrun hR
  rw [if_neg k12] at hrun
  simp only [Gen0.FMN.rb_cmpCode_eq_one, k12, ite_false]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR ?_ ?_).mono ?_
  · ak_side
  · intro h; exact absurd h (by decide)
  rintro o τ ⟨⟨r, rfl⟩, m41, _, rfl, hR, hF⟩
  simp only [Post.bind_ok']
  g0_norm hR
  try rw [hw] at hR
  rw [sp_arg hG hj1 32 (by decide), a11, sp_arg hG hj1 64 (by decide), a21, v96] at hR
  replace hG := Ag.keep hG hF
  replace v32 := (sp_Wk hF (by decide)).trans v32
  replace v96 := (sp_Wk hF (by decide)).trans v96
  replace v1088 := (sp_Wk hF (by decide)).trans v1088
  replace v1120 := (sp_Wk hF (by decide)).trans v1120
  clear hF
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  exact sp_ok hrun hR


end Gen0.AK

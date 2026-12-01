/-
  gen0's account_keychain view is_admin_key refines its ledger op.
-/
import Gen0.AK.Views

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

theorem run_is_admin_key (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain op_is_admin_key args arrs S =
      (.ok, if args 1 = args 0 ∧ S.get (21, args 0, 0) = 0 then (S.set (1, 0, 0) 0).set (1, 0, 0) 1
        else if S.get (8, args 0, args 1) = 0 ∧ S.get (6, args 0, args 1) ≠ 0 ∧
            S.get (25, 0, 0) < S.get (6, args 0, args 1) ∧ S.get (32, 0, 0) = 1 ∧ S.get (9, args 0, args 1) = 1 then
          (S.set (1, 0, 0) 0).set (1, 0, 0) 1
        else S.set (1, 0, 0) 0) := by
  by_cases h0 : args 1 = args 0 ∧ S.get (21, args 0, 0) = 0
  · obtain ⟨h0, h21⟩ := h0
    av_run op_is_admin_key
  rw [av_if_neg h0]
  by_cases ha : args 1 = args 0
  · have h21 : ¬ S.get (21, args 0, 0) = 0 := fun h => h0 ⟨ha, h⟩
    clear ha h0
    by_cases h8 : S.get (8, args 0, args 1) = 0 <;> by_cases h6 : S.get (6, args 0, args 1) = 0 <;>
        by_cases h25 : S.get (25, 0, 0) < S.get (6, args 0, args 1) <;> by_cases h32 : S.get (32, 0, 0) = 1 <;>
        by_cases h9 : S.get (9, args 0, args 1) = 1 <;> av_run op_is_admin_key
  · by_cases h8 : S.get (8, args 0, args 1) = 0 <;> by_cases h6 : S.get (6, args 0, args 1) = 0 <;>
        by_cases h25 : S.get (25, 0, 0) < S.get (6, args 0, args 1) <;> by_cases h32 : S.get (32, 0, 0) = 1 <;>
        by_cases h9 : S.get (9, args 0, args 1) = 1 <;> av_run op_is_admin_key

set_option maxHeartbeats 2000000 in
theorem is_admin_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_is_admin_key" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_is_admin_key (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1344 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1344 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  obtain ⟨A0, hA0⟩ : ∃ v, W σ.mem a.toNat = v := ⟨_, rfl⟩
  obtain ⟨A1, hA1⟩ : ∃ v, W σ.mem (a.toNat + 32) = v := ⟨_, rfl⟩
  obtain ⟨A2, hA2⟩ : ∃ v, W σ.mem (a.toNat + 64) = v := ⟨_, rfl⟩
  obtain ⟨A3, hA3⟩ : ∃ v, W σ.mem (a.toNat + 96) = v := ⟨_, rfl⟩
  have e0 : argv σ.mem a.toNat 0 = A0 := by rw [av_argv, Nat.mul_zero, Nat.add_zero, hA0]
  have e1 : argv σ.mem a.toNat 1 = A1 := by rw [av_argv, Nat.mul_one, hA1]
  have e2 : argv σ.mem a.toNat 2 = A2 := by rw [av_argv, hA2]
  have e3 : argv σ.mem a.toNat 3 = A3 := by rw [av_argv, hA3]
  apply sx_call F.is_admin_key rfl (by omega)
  simp only [g0_tlg_account_keychain_is_admin_key]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have b0 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have b1 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have b2 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have b3 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  rw [run_is_admin_key, e0, e1]
  obtain ⟨K21, hK21⟩ : ∃ v, S.get (21, A0, 0) = v := ⟨_, rfl⟩
  obtain ⟨X, hX⟩ : ∃ v, S.get (6, A0, A1) = v := ⟨_, rfl⟩
  obtain ⟨R, hRv⟩ : ∃ v, S.get (8, A0, A1) = v := ⟨_, rfl⟩
  obtain ⟨T, hT⟩ : ∃ v, S.get (25, 0, 0) = v := ⟨_, rfl⟩
  obtain ⟨Pp, hP⟩ : ∃ v, S.get (32, 0, 0) = v := ⟨_, rfl⟩
  obtain ⟨K, hK⟩ : ∃ v, S.get (9, A0, A1) = v := ⟨_, rfl⟩
  have hbR : R ≤ 1 := hRv ▸ H.bools _ _ hR 8 A0 A1 (by simp [BoolSt])
  have hbK : K ≤ 1 := hK ▸ H.bools _ _ hR 9 A0 A1 (by simp [BoolSt])
  rw [hK21, hX, hRv, hT, hP, hK]
  repeat sx_step
  -- put(out_bool, w, w, w)
  refine (H.put _ _ _ _ _ _ hR1 ?_ ?_).mono ?_
  · ak_side
  · intro _; g0_norm_goal; rw [hw, z1]; omega
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hR2
  rw [hw, z1] at hR2
  have hA2 := Ag.keep hA1 hF2
  have z2 : W m2 M.wb = 0 := (av_z hA2).trans z1
  have b02 : W m2 a.toNat = A0 := (av_arg0 hA2 hj1).trans b0
  have b12 : W m2 (a.toNat + 32) = A1 := (av_arg hA2 hj1 32 (by omega)).trans b1
  sx_step
  -- the root test, joined
  refine av_join (pre := [_]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = av_st σ M.w a cv m cr ∧
      H.Rel m (S.set (1, 0, 0) 0) ∧ Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧
      cv = if A1 = A0 ∧ K21 = 0 then 1 else 0) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [b12, b02]
    by_cases h0 : A1 = A0
    · rw [av_if_pos (av_eq1 h0)]
      repeat sx_step
      -- get(w + 1056, retired_root, a, w)
      refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      · ak_side
      rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
      g0_norm hW3
      g0_norm hF3
      simp only [Post.bind_ok']
      rw [hw] at hW3 hF3
      rw [b02, z2] at hW3
      simp [Ledger.Store.get_set, hK21] at hW3
      have hA3 := av_ag hA2 hF3 (by omega)
      have z3 : W m3 M.wb = 0 := (av_z hA3).trans z1
      repeat sx_step
      refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, rfl⟩
      simp only [Post.bind_ok']
      g0_norm_goal
      rw [hw, hW3, z3]
      by_cases h21 : K21 = 0
      · rw [av_if_pos (av_eq1 h21)]
        repeat sx_step
        av_inv ⟨_, _, _, rfl, hR3, hA3, by rw [av_if_pos ⟨h0, h21⟩]; rfl⟩
      · rw [av_if_neg (av_eq1' h21)]
        repeat sx_step
        av_inv ⟨_, _, _, rfl, hR3, hA3, by rw [av_if_neg (fun h => h21 h.2)]; rfl⟩
    · rw [av_if_neg (av_eq1' h0)]
      repeat sx_step
      av_inv ⟨_, _, _, rfl, hR2, hA2, by rw [av_if_neg (fun h => h0 h.1)]; rfl⟩
  rintro s ⟨m3, cr3, cv3, rfl, hR3, hA3, hcv⟩
  clear hR2 hA2 hF2 z2 b02 b12
  simp only [av_st]
  have z3 : W m3 M.wb = 0 := (av_z hA3).trans z1
  by_cases hc1 : A1 = A0 ∧ K21 = 0
  · rw [av_if_pos hc1] at hcv
    subst hcv
    rw [av_if_pos hc1]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
    g0_norm hW4
    g0_norm hF4
    simp only [Post.bind_ok']
    rw [hw] at hW4 hF4
    have hR4 := av_rel H hR3 hF4 (by omega)
    have hA4 := av_agf hA3 hF4 (by omega)
    have z4 : W m4 M.wb = 0 := (av_z hA4).trans z1
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR4 ?_ ?_).mono ?_
    · ak_side
    · intro _; g0_norm_goal; rw [hw, hW4]; decide
    rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
    simp only [Post.bind_ok']
    g0_norm hR5
    rw [hw, z4, hW4] at hR5
    repeat sx_step
    refine ⟨0, m5, c5, rfl, rfl, ?_⟩
    simp only [Matches]
    exact ⟨by trivial, hR5⟩
  rw [av_if_neg hc1] at hcv
  subst hcv
  refine av_gen fun Q' hQ' => ?_
  have b03 : W m3 a.toNat = A0 := (av_arg0 hA3 hj1).trans b0
  have b13 : W m3 (a.toNat + 32) = A1 := (av_arg hA3 hj1 32 (by omega)).trans b1
  repeat sx_step
  -- get(w + 1056, key_expiry, a, a + 32)
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  rw [b03, b13] at hW4
  simp [Ledger.Store.get_set, hX] at hW4
  have hA4 := av_ag hA3 hF4 (by omega)
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw] at hW5 hF5
  rw [hW4] at hW5
  have hR5 := av_rel H hR4 hF5 (by omega)
  have hA5 := av_agf hA4 hF5 (by omega)
  have b05 : W m5 a.toNat = A0 := (av_arg0 hA5 hj1).trans b0
  have b15 : W m5 (a.toNat + 32) = A1 := (av_arg hA5 hj1 32 (by omega)).trans b1
  clear hW4 hF4 hF5 hR3 hR4 hA3 hA4 b03 b13
  repeat sx_step
  -- get(w + 1056, key_revoked, a, a + 32)
  refine (H.get _ _ _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw] at hW6 hF6
  rw [b05, b15] at hW6
  simp [Ledger.Store.get_set, hRv] at hW6
  have hA6 := av_ag hA5 hF6 (by omega)
  have x6 : W m6 (M.wb + 32) = X := (av_Wo hF6 (by omega) (by omega)).trans hW5
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  g0_norm hW7
  g0_norm hF7
  simp only [Post.bind_ok']
  rw [hw] at hW7 hF7
  rw [hW6] at hW7
  have hR7 := av_rel H hR6 hF7 (by omega)
  have hA7 := av_agf hA6 hF7 (by omega)
  have x7 : W m7 (M.wb + 32) = X := (av_Wf hF7 (by omega)).trans x6
  have z7 : W m7 M.wb = 0 := (av_z hA7).trans z1
  clear hW5 hW6 hF6 hF7 x6 hR5 hR6 hA5 hA6 b05 b15
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW7, z7]
  by_cases hb : R = 0
  case neg =>
    rw [av_if_neg (av_eq1' (by simp [hb]))]
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m7, c7, rfl, rfl, ?_⟩
    simp only [Matches]
    refine ⟨by trivial, ?_⟩
    rw [av_if_neg hc1, av_if_neg (fun h => hb h.1)]
    exact hR7
  rw [av_if_pos (av_eq1 (by simp [hb]))]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, x7, z7]
  by_cases hx : X = 0
  case pos =>
    rw [av_if_neg (av_ne1' hx)]
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m7, c7, rfl, rfl, ?_⟩
    simp only [Matches]
    refine ⟨by trivial, ?_⟩
    rw [av_if_neg hc1, av_if_neg (fun h => h.2.1 hx)]
    exact hR7
  rw [av_if_pos (av_ne1 hx)]
  repeat sx_step
  -- get(w + 1088, block_timestamp, w, w)
  refine (H.get _ _ _ _ _ _ hR7 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hW8, hF8⟩
  g0_norm hW8
  g0_norm hF8
  simp only [Post.bind_ok']
  rw [hw] at hW8 hF8
  rw [z7] at hW8
  simp [Ledger.Store.get_set, hT] at hW8
  have hA8 := av_ag hA7 hF8 (by omega)
  have x8 : W m8 (M.wb + 32) = X := (av_Wo hF8 (by omega) (by omega)).trans x7
  have z8 : W m8 M.wb = 0 := (av_z hA8).trans z1
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW8, x8]
  by_cases ht : T < X
  case neg =>
    rw [av_if_neg (av_eq0' ht)]
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m8, c8, rfl, rfl, ?_⟩
    simp only [Matches]
    refine ⟨by trivial, ?_⟩
    rw [av_if_neg hc1, av_if_neg (fun h => ht h.2.2.1)]
    exact hR8
  rw [av_if_pos (av_eq0 ht)]
  repeat sx_step
  -- get(w + 1120, pre_t14, w, w)
  refine (H.get _ _ _ _ _ _ hR8 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hW9, hF9⟩
  g0_norm hW9
  g0_norm hF9
  simp only [Post.bind_ok']
  rw [hw] at hW9 hF9
  rw [z8] at hW9
  simp [Ledger.Store.get_set, hP] at hW9
  have hA9 := av_ag hA8 hF9 (by omega)
  have z9 : W m9 M.wb = 0 := (av_z hA9).trans z1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
  g0_norm hW10
  g0_norm hF10
  simp only [Post.bind_ok']
  rw [hw] at hW10 hF10
  have hR10 := av_rel H hR9 hF10 (by omega)
  have hA10 := av_agf hA9 hF10 (by omega)
  have p10 : W m10 (M.wb + 1120) = Pp := (av_Wf hF10 (by omega)).trans hW9
  have b010 : W m10 a.toNat = A0 := (av_arg0 hA10 hj1).trans b0
  have b110 : W m10 (a.toNat + 32) = A1 := (av_arg hA10 hj1 32 (by omega)).trans b1
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, p10, hW10]
  by_cases hp : Pp = 1
  case neg =>
    rw [av_if_neg (av_eq1' hp)]
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m10, c10, rfl, rfl, ?_⟩
    simp only [Matches]
    refine ⟨by trivial, ?_⟩
    rw [av_if_neg hc1, av_if_neg (fun h => hp h.2.2.2.1)]
    exact hR10
  rw [av_if_pos (av_eq1 hp)]
  repeat sx_step
  -- get(w + 1184, key_admin, a, a + 32)
  refine (H.get _ _ _ _ _ _ hR10 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hW11, hF11⟩
  g0_norm hW11
  g0_norm hF11
  simp only [Post.bind_ok']
  rw [hw] at hW11 hF11
  rw [b010, b110] at hW11
  simp [Ledger.Store.get_set, hK] at hW11
  have hA11 := av_ag hA10 hF11 (by omega)
  repeat sx_step
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
  g0_norm hW12
  g0_norm hF12
  simp only [Post.bind_ok']
  rw [hw] at hW12 hF12
  rw [hW11] at hW12
  have hR12 := av_rel H hR11 hF12 (by omega)
  have hA12 := av_agf hA11 hF12 (by omega)
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m13, c13, rfl, hW13, hF13⟩
  g0_norm hW13
  g0_norm hF13
  simp only [Post.bind_ok']
  rw [hw] at hW13 hF13
  have hR13 := av_rel H hR12 hF13 (by omega)
  have hA13 := av_agf hA12 hF13 (by omega)
  have k13 : W m13 (M.wb + 1184) = if K = 0 then 0 else 1 := (av_Wf hF13 (by omega)).trans hW12
  have z13 : W m13 M.wb = 0 := (av_z hA13).trans z1
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, k13, hW13]
  by_cases hk : K = 0
  case pos =>
    rw [av_if_neg (av_eq1' (by simp [hk]))]
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m13, c13, rfl, rfl, ?_⟩
    simp only [Matches]
    refine ⟨by trivial, ?_⟩
    rw [av_if_neg hc1, av_if_neg (fun h => by omega)]
    exact hR13
  have hk1 : K = 1 := by omega
  rw [av_if_pos (av_eq1 (by simp [hk]))]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m14, c14, rfl, hW14, hF14⟩
  g0_norm hW14
  g0_norm hF14
  simp only [Post.bind_ok']
  rw [hw] at hW14 hF14
  have hR14 := av_rel H hR13 hF14 (by omega)
  have hA14 := av_agf hA13 hF14 (by omega)
  have z14 : W m14 M.wb = 0 := (av_z hA14).trans z1
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR14 ?_ ?_).mono ?_
  · ak_side
  · intro _; g0_norm_goal; rw [hw, hW14]; decide
  rintro o τ ⟨⟨r, rfl⟩, m15, c15, rfl, hR15, hF15⟩
  simp only [Post.bind_ok']
  g0_norm hR15
  rw [hw, z14, hW14] at hR15
  repeat sx_step
  subst hQ'
  sx_red
  refine ⟨0, m15, c15, rfl, rfl, ?_⟩
  simp only [Matches]
  refine ⟨by trivial, ?_⟩
  rw [av_if_neg hc1, av_if_pos ⟨hb, hx, ht, hp, hk1⟩]
  exact hR15

end Gen0.AK

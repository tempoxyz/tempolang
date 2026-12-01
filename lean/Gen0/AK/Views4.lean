/-
  gen0's account_keychain apply_limit (one spending limit's row) refines its ledger op.
-/
import Gen0.AK.Views

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

theorem av_dec_t {p : Prop} [Decidable p] (h : p) : ¬ Tl0.bool (decide p) = 0#64 := by
  rw [decide_eq_true h]; decide
theorem av_dec_f {p : Prop} [Decidable p] (h : ¬ p) : ¬¬ Tl0.bool (decide p) = 0#64 := by
  rw [decide_eq_false h]; decide

theorem run_apply_limit (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain op_apply_limit args arrs S =
      if args 2 ≤ 340282366920938463463374607431768211455 then
        if args 3 = 0 then
          (.ok, (((S.set (10, args 0, args 1) (args 2)).set (11, args 0, args 1) (args 2)).set (12, args 0, args 1)
            (args 3)).set (13, args 0, args 1) 0)
        else if args 3 ≤ 18446744073709551615 then
          if S.get (25, 0, 0) ≤ 18446744073709551615 - args 3 then
            (.ok, (((S.set (10, args 0, args 1) (args 2)).set (11, args 0, args 1) (args 2)).set (12, args 0, args 1)
              (args 3)).set (13, args 0, args 1) (S.get (25, 0, 0) + args 3))
          else
            (.ok, (((S.set (10, args 0, args 1) (args 2)).set (11, args 0, args 1) (args 2)).set (12, args 0, args 1)
              (args 3)).set (13, args 0, args 1) 18446744073709551615)
        else (.stop .underflow, S)
      else (.stop (.revert "InvalidSpendingLimit"), S) := by
  by_cases h2 : args 2 ≤ 340282366920938463463374607431768211455
  · rw [av_if_pos h2]
    by_cases h3 : args 3 = 0
    · rw [av_if_pos h3]
      av_run op_apply_limit
    · rw [av_if_neg h3]
      by_cases h4 : args 3 ≤ 18446744073709551615
      · rw [av_if_pos h4]
        by_cases h5 : S.get (25, 0, 0) ≤ 18446744073709551615 - args 3
        · have h6 : S.get (25, 0, 0) + args 3 < 2 ^ 256 := by omega
          rw [av_if_pos h5]
          av_run op_apply_limit
        · rw [av_if_neg h5]
          av_run op_apply_limit
      · rw [av_if_neg h4]
        av_run op_apply_limit
  · rw [av_if_neg h2]
    av_run op_apply_limit

set_option maxHeartbeats 2000000 in
theorem apply_limit_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_apply_limit" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_apply_limit (argv σ.mem a.toNat) arrs S)) := by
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
  apply sx_call F.apply_limit rfl (by omega)
  simp only [g0_tlg_account_keychain_apply_limit]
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
  rw [run_apply_limit, e0, e1, e2, e3]
  obtain ⟨T, hT⟩ : ∃ v, S.get (25, 0, 0) = v := ⟨_, rfl⟩
  rw [hT]
  refine av_gen fun Q' hQ' => ?_
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  have hR2 := av_rel H hR1 hF2 (by omega)
  have hA2 := av_agf hA1 hF2 (by omega)
  have b22 : W m2 (a.toNat + 64) = A2 := (av_arg hA2 hj1 64 (by omega)).trans b2
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, b22, hW2]
  by_cases hL : A2 ≤ 340282366920938463463374607431768211455
  case neg =>
    rw [av_if_neg (av_ne2' (by omega))]
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨8, m2, c2, rfl, rfl, ?_⟩
    rw [av_if_neg hL]
    exact ⟨rfl, hR2⟩
  rw [av_if_pos (av_ne2 (by omega))]
  repeat sx_step
  have z2 : W m2 M.wb = 0 := (av_z hA2).trans z1
  have b02 : W m2 a.toNat = A0 := (av_arg0 hA2 hj1).trans b0
  have b12 : W m2 (a.toNat + 32) = A1 := (av_arg hA2 hj1 32 (by omega)).trans b1
  -- put(limit_remaining, a, a + 32, a + 64)
  refine (H.put _ _ _ _ _ _ hR2 ?_ ?_).mono ?_
  · ak_side
  · ak_nb
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [b02, b12, b22] at hR3
  have hA3 := Ag.keep hA2 hF3
  have b03 : W m3 a.toNat = A0 := (av_arg0 hA3 hj1).trans b0
  have b13 : W m3 (a.toNat + 32) = A1 := (av_arg hA3 hj1 32 (by omega)).trans b1
  have b23 : W m3 (a.toNat + 64) = A2 := (av_arg hA3 hj1 64 (by omega)).trans b2
  repeat sx_step
  -- put(limit_max, a, a + 32, a + 64)
  refine (H.put _ _ _ _ _ _ hR3 ?_ ?_).mono ?_
  · ak_side
  · ak_nb
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [b03, b13, b23] at hR4
  have hA4 := Ag.keep hA3 hF4
  have b04 : W m4 a.toNat = A0 := (av_arg0 hA4 hj1).trans b0
  have b14 : W m4 (a.toNat + 32) = A1 := (av_arg hA4 hj1 32 (by omega)).trans b1
  have b34 : W m4 (a.toNat + 96) = A3 := (av_arg hA4 hj1 96 (by omega)).trans b3
  repeat sx_step
  -- put(limit_period, a, a + 32, a + 96)
  refine (H.put _ _ _ _ _ _ hR4 ?_ ?_).mono ?_
  · ak_side
  · ak_nb
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [b04, b14, b34] at hR5
  have hA5 := Ag.keep hA4 hF5
  have b05 : W m5 a.toNat = A0 := (av_arg0 hA5 hj1).trans b0
  have b15 : W m5 (a.toNat + 32) = A1 := (av_arg hA5 hj1 32 (by omega)).trans b1
  have b35 : W m5 (a.toNat + 96) = A3 := (av_arg hA5 hj1 96 (by omega)).trans b3
  have z5 : W m5 M.wb = 0 := (av_z hA5).trans z1
  clear hR2 hR3 hR4 hF2 hF3 hF4 hA2 hA3 hA4 b02 b12 b22 b03 b13 b23 b04 b14 b34 hW2
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, b35, z5]
  by_cases hP : A3 = 0
  · rw [av_if_pos (av_eq1 hP)]
    repeat sx_step
    -- put(limit_period_end, a, a + 32, w)
    refine (H.put _ _ _ _ _ _ hR5 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hF6⟩
    simp only [Post.bind_ok']
    g0_norm hR6
    rw [hw, b05, b15, z5] at hR6
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m6, c6, rfl, rfl, ?_⟩
    rw [av_if_pos hL, av_if_pos hP]
    exact ⟨rfl, hR6⟩
  rw [av_if_neg (av_eq1' hP)]
  repeat sx_step
  -- get(w + 1056, block_timestamp, w, w)
  refine (H.get _ _ _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw] at hW6 hF6
  rw [z5] at hW6
  simp [Ledger.Store.get_set, hT] at hW6
  have hA6 := av_ag hA5 hF6 (by omega)
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  g0_norm hW7
  g0_norm hF7
  simp only [Post.bind_ok']
  rw [hw] at hW7 hF7
  have hR7 := av_rel H hR6 hF7 (by omega)
  have hA7 := av_agf hA6 hF7 (by omega)
  have b37 : W m7 (a.toNat + 96) = A3 := (av_arg hA7 hj1 96 (by omega)).trans b3
  have t7 : W m7 (M.wb + 1056) = T := (av_Wf hF7 (by omega)).trans hW6
  repeat sx_step
  -- lr_sub(w + 1120, w + 1088, a + 96) != 0
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
  g0_norm hW8
  g0_norm hF8
  simp only [Post.bind_ok']
  rw [hw] at hW8 hF8
  rw [hW7, b37] at hW8
  g0_norm_goal
  rw [hw, hW7, b37]
  have hR8 := av_rel H hR7 hF8 (by omega)
  have hA8 := av_agf hA7 hF8 (by omega)
  by_cases hU : 18446744073709551615 < A3
  · rw [av_if_pos (av_dec_t hU)]
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨Gen0.LR_FAULT, m8, c8, rfl, rfl, ?_⟩
    rw [av_if_pos hL, av_if_neg hP, av_if_neg (by omega)]
    rfl
  rw [av_if_neg (av_dec_f hU)]
  rw [sub_mod_of_le (by decide) (by omega)] at hW8
  have t8 : W m8 (M.wb + 1056) = T := (av_Wf hF8 (by omega)).trans t7
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t8, hW8]
  have b08 : W m8 a.toNat = A0 := (av_arg0 hA8 hj1).trans b0
  have b18 : W m8 (a.toNat + 32) = A1 := (av_arg hA8 hj1 32 (by omega)).trans b1
  have b38 : W m8 (a.toNat + 96) = A3 := (av_arg hA8 hj1 96 (by omega)).trans b3
  have z8 : W m8 M.wb = 0 := (av_z hA8).trans z1
  by_cases hTl : T ≤ 18446744073709551615 - A3
  · rw [av_if_pos (av_ne2 (by omega))]
    repeat sx_step
    -- get(w + 1056, block_timestamp, w, w)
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
    simp [Ledger.Store.get_set, hT] at hW9
    have hA9 := av_ag hA8 hF9 (by omega)
    have b39 : W m9 (a.toNat + 96) = A3 := (av_arg hA9 hj1 96 (by omega)).trans b3
    repeat sx_step
    -- lr_add(w + 1088, w + 1056, a + 96) != 0
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
    g0_norm hW10
    g0_norm hF10
    simp only [Post.bind_ok']
    rw [hw] at hW10 hF10
    rw [hW9, b39, Nat.mod_eq_of_lt (by omega)] at hW10
    g0_norm_goal
    rw [hw, hW9, b39]
    have hR10 := av_rel H hR9 hF10 (by omega)
    have hA10 := av_agf hA9 hF10 (by omega)
    rw [av_if_neg (av_dec_f (show ¬ 2 ^ 256 ≤ T + A3 by omega))]
    have b010 : W m10 a.toNat = A0 := (av_arg0 hA10 hj1).trans b0
    have b110 : W m10 (a.toNat + 32) = A1 := (av_arg hA10 hj1 32 (by omega)).trans b1
    repeat sx_step
    -- put(limit_period_end, a, a + 32, w + 1088)
    refine (H.put _ _ _ _ _ _ hR10 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hF11⟩
    simp only [Post.bind_ok']
    g0_norm hR11
    rw [hw, b010, b110, hW10] at hR11
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m11, c11, rfl, rfl, ?_⟩
    rw [av_if_pos hL, av_if_neg hP, av_if_pos (by omega), av_if_pos hTl]
    exact ⟨rfl, hR11⟩
  · rw [av_if_neg (av_ne2' (by omega))]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
    g0_norm hW9
    g0_norm hF9
    simp only [Post.bind_ok']
    rw [hw] at hW9 hF9
    have hR9 := av_rel H hR8 hF9 (by omega)
    have hA9 := av_agf hA8 hF9 (by omega)
    have b09 : W m9 a.toNat = A0 := (av_arg0 hA9 hj1).trans b0
    have b19 : W m9 (a.toNat + 32) = A1 := (av_arg hA9 hj1 32 (by omega)).trans b1
    repeat sx_step
    -- put(limit_period_end, a, a + 32, w + 1056)
    refine (H.put _ _ _ _ _ _ hR9 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hF10⟩
    simp only [Post.bind_ok']
    g0_norm hR10
    rw [hw, b09, b19, hW9] at hR10
    repeat sx_step
    subst hQ'
    sx_red
    refine ⟨0, m10, c10, rfl, rfl, ?_⟩
    rw [av_if_pos hL, av_if_neg hP, av_if_pos (by omega), av_if_neg hTl]
    exact ⟨rfl, hR10⟩

end Gen0.AK

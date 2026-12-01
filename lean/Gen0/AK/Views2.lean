/-
  gen0's account_keychain views is_key_authorization_witness_burned and get_key refine their ledger ops.
-/
import Gen0.AK.Views

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0

theorem run_burned (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain op_is_key_authorization_witness_burned args arrs S =
      (.ok, S.set (1, 0, 0) (if S.get (16, args 0, args 1) = 1 then 1 else 0)) := by
  by_cases h : S.get (16, args 0, args 1) = 1
  · av_run op_is_key_authorization_witness_burned
  · av_run op_is_key_authorization_witness_burned


theorem is_key_authorization_witness_burned_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_is_key_authorization_witness_burned" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_is_key_authorization_witness_burned (argv σ.mem a.toNat) arrs S)) := by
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
  apply sx_call F.is_key_authorization_witness_burned rfl (by omega)
  simp only [g0_tlg_account_keychain_is_key_authorization_witness_burned]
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
  rw [run_burned, e0, e1]
  repeat sx_step
  -- get(w + 1056, witnesses, a, a + 32)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  rw [b0, b1] at hW2
  have hbo : S.get (16, A0, A1) ≤ 1 := H.bools _ _ hR 16 A0 A1 (by simp [BoolSt])
  have hA2 := av_ag hA1 hF2 (by omega)
  repeat sx_step
  -- lr_bool(w + 1056)
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw] at hW3 hF3
  rw [hW2] at hW3
  have hR3 := av_rel H hR2 hF3 (by omega)
  have hA3 := av_agf hA2 hF3 (by omega)
  repeat sx_step
  -- lr_set(w + 1088, 1)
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
  have e34 : W m4 (M.wb + 1056) = W m3 (M.wb + 1056) := av_Wf hF4 (by omega)
  have z4 : W m4 M.wb = 0 := (av_z hA4).trans z1
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) == 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, e34, hW3, hW4]
  by_cases hb : S.get (16, A0, A1) = 0
  · simp (config := { decide := true }) only [hb, ite_true, av_cmp1, ite_false]
    repeat sx_step
    -- put(out_bool, w, w, w)
    refine (H.put _ _ _ _ _ _ hR4 ?_ ?_).mono ?_
    · ak_side
    · intro _; g0_norm_goal; rw [hw, z4]; omega
    rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
    simp only [Post.bind_ok']
    g0_norm hR5
    rw [hw, z4] at hR5
    repeat sx_step
    refine ⟨0, m5, c5, rfl, rfl, ?_⟩
    simp only [Matches, hb]
    exact ⟨by trivial, hR5⟩
  · have h1 : S.get (16, A0, A1) = 1 := by omega
    simp (config := { decide := true }) only [hb, ite_true, av_cmp1, ite_false]
    repeat sx_step
    -- lr_set(w + 1056, 1)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
    g0_norm hW5
    g0_norm hF5
    simp only [Post.bind_ok']
    rw [hw] at hW5 hF5
    have hR5 := av_rel H hR4 hF5 (by omega)
    have hA5 := av_agf hA4 hF5 (by omega)
    have z5 : W m5 M.wb = 0 := (av_z hA5).trans z1
    repeat sx_step
    -- put(out_bool, w, w, w + 1056)
    refine (H.put _ _ _ _ _ _ hR5 ?_ ?_).mono ?_
    · ak_side
    · intro _; g0_norm_goal; rw [hw, hW5]; decide
    rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hF6⟩
    simp only [Post.bind_ok']
    g0_norm hR6
    rw [hw, z5, hW5] at hR6
    repeat sx_step
    refine ⟨0, m6, c6, rfl, rfl, ?_⟩
    simp only [Matches, h1, ite_true]
    exact ⟨by trivial, hR6⟩


theorem run_get_key (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain op_get_key args arrs S =
      (.ok, if S.get (6, args 0, args 1) ≠ 0 ∧ S.get (8, args 0, args 1) = 0 then
        ((((S.set (4, 0, 0) (if S.get (8, args 0, args 1) = 1 then 1 else 0)).set (2, 0, 0) (S.get (5, args 0, args 1))).set
          (0, 0, 0) (args 1)).set (3, 0, 0) (S.get (6, args 0, args 1))).set (1, 0, 0)
          (if S.get (7, args 0, args 1) = 1 then 1 else 0)
      else ((((S.set (4, 0, 0) (if S.get (8, args 0, args 1) = 1 then 1 else 0)).set (2, 0, 0) 0).set (0, 0, 0) 0).set
          (3, 0, 0) 0).set (1, 0, 0) 0) := by
  by_cases h6 : S.get (6, args 0, args 1) = 0 <;> by_cases h8 : S.get (8, args 0, args 1) = 1 <;>
    by_cases h8' : S.get (8, args 0, args 1) = 0 <;> by_cases h7 : S.get (7, args 0, args 1) = 1 <;>
    av_run op_get_key

set_option maxHeartbeats 1000000 in
theorem get_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_get_key" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.account_keychain op_get_key (argv σ.mem a.toNat) arrs S)) := by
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
  apply sx_call F.get_key rfl (by omega)
  simp only [g0_tlg_account_keychain_get_key]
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
  rw [run_get_key, e0, e1]
  obtain ⟨X, hX⟩ : ∃ v, S.get (6, A0, A1) = v := ⟨_, rfl⟩
  obtain ⟨R, hRv⟩ : ∃ v, S.get (8, A0, A1) = v := ⟨_, rfl⟩
  obtain ⟨G, hG⟩ : ∃ v, S.get (5, A0, A1) = v := ⟨_, rfl⟩
  obtain ⟨N, hN⟩ : ∃ v, S.get (7, A0, A1) = v := ⟨_, rfl⟩
  have hbR : R ≤ 1 := hRv ▸ H.bools _ _ hR 8 A0 A1 (by simp [BoolSt])
  have hbN : N ≤ 1 := hN ▸ H.bools _ _ hR 7 A0 A1 (by simp [BoolSt])
  rw [hX, hRv, hG, hN]
  repeat sx_step
  -- get(w + 1056, key_expiry, a, a + 32)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  rw [b0, b1, hX] at hW2
  have hA2 := av_ag hA1 hF2 (by omega)
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw] at hW3 hF3
  rw [hW2] at hW3
  have hR3 := av_rel H hR2 hF3 (by omega)
  have hA3 := av_agf hA2 hF3 (by omega)
  have b03 : W m3 a.toNat = A0 := (av_arg0 hA3 hj1).trans b0
  have b13 : W m3 (a.toNat + 32) = A1 := (av_arg hA3 hj1 32 (by omega)).trans b1
  clear hW2 hF2 hF3
  repeat sx_step
  -- get(w + 1056, key_revoked, a, a + 32)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  · ak_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  rw [b03, b13, hRv] at hW4
  have hA4 := av_ag hA3 hF4 (by omega)
  have x4 : W m4 (M.wb + 32) = X := (av_Wo hF4 (by omega) (by omega)).trans hW3
  clear hF4 hW3
  repeat sx_step
  -- lr_bool(w + 1056)
  refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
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
  have x5 : W m5 (M.wb + 32) = X := (av_Wf hF5 (by omega)).trans x4
  clear hF5 hW4 x4
  repeat sx_step
  -- lr_set(w + 1088, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · ak_side
  · ak_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw] at hW6 hF6
  have hR6 := av_rel H hR5 hF6 (by omega)
  have hA6 := av_agf hA5 hF6 (by omega)
  have x6 : W m6 (M.wb + 32) = X := (av_Wf hF6 (by omega)).trans x5
  have v6 : W m6 (M.wb + 1056) = if R = 0 then 0 else 1 := (av_Wf hF6 (by omega)).trans hW5
  have z6 : W m6 M.wb = 0 := (av_z hA6).trans z1
  clear hF6 hW5 x5
  -- out_rev, joined
  refine av_join (pre := [_, _]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = av_st σ M.w a cv m cr ∧
      H.Rel m (S.set (4, 0, 0) (if R = 1 then 1 else 0)) ∧
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ W m (M.wb + 32) = X) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, v6, hW6]
    by_cases hb : R = 0
    · simp (config := { decide := true }) only [hb, ite_true, av_cmp1, ite_false]
      repeat sx_step
      -- put(out_rev, w, w, w)
      refine (H.put _ _ _ _ _ _ hR6 ?_ ?_).mono ?_
      · ak_side
      · intro _; g0_norm_goal; rw [hw, z6]; omega
      rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hF7⟩
      simp only [Post.bind_ok']
      g0_norm hR7
      rw [hw, z6] at hR7
      repeat sx_step
      refine Or.inl ⟨_, _, _, rfl, ?_, Ag.keep hA6 hF7,
        (W_congr fun x h1 h2 => hF7 x (Or.inl ⟨by omega, by omega⟩)).trans x6⟩
      exact hR7
    · have h1 : R = 1 := by omega
      simp (config := { decide := true }) only [hb, ite_true, av_cmp1, ite_false]
      repeat sx_step
      -- lr_set(w + 1056, 1)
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
      have x7 : W m7 (M.wb + 32) = X := (av_Wf hF7 (by omega)).trans x6
      have z7 : W m7 M.wb = 0 := (av_z hA7).trans z1
      repeat sx_step
      -- put(out_rev, w, w, w + 1056)
      refine (H.put _ _ _ _ _ _ hR7 ?_ ?_).mono ?_
      · ak_side
      · intro _; g0_norm_goal; rw [hw, hW7]; decide
      rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hF8⟩
      simp only [Post.bind_ok']
      g0_norm hR8
      rw [hw, z7, hW7] at hR8
      repeat sx_step
      av_inv ⟨_, _, _, rfl, by rw [av_if_pos h1]; exact hR8, Ag.keep hA7 hF8,
        (W_congr fun x h1 h2 => hF8 x (Or.inl ⟨by omega, by omega⟩)).trans x7⟩
  rintro s ⟨m7, cr7, cv7, rfl, hR7, hA7, x7⟩
  clear hR2 hR3 hR4 hR5 hR6 hA2 hA3 hA4 hA5 hA6 hW6 v6 x6 z6 b03 b13
  simp only [av_st]
  have z7 : W m7 M.wb = 0 := (av_z hA7).trans z1
  have b07 : W m7 a.toNat = A0 := (av_arg0 hA7 hj1).trans b0
  have b17 : W m7 (a.toNat + 32) = A1 := (av_arg hA7 hj1 32 (by omega)).trans b1
  sx_step
  -- the key test, joined
  refine av_join (pre := [_]) (fun s => ∃ (m : Mem) (cr : Bool) (cv : Word), s = av_st σ M.w a cv m cr ∧
      H.Rel m (S.set (4, 0, 0) (if R = 1 then 1 else 0)) ∧
      Ag (Own M.wb M.fl a.toNat) M.wb m1 m ∧ W m (M.wb + 32) = X ∧ cv = if X ≠ 0 ∧ R = 0 then 1 else 0) ?_ ?_
  · repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, x7, z7]
    by_cases hx : X = 0
    · rw [av_if_neg (av_ne1' hx)]
      repeat sx_step
      av_inv ⟨_, _, _, rfl, hR7, hA7, x7, by rw [av_if_neg (fun h => h.1 hx)]; rfl⟩
    rw [av_if_pos (av_ne1 hx)]
    repeat sx_step
    -- get(w + 1056, key_revoked, a, a + 32)
    refine (H.get _ _ _ _ _ _ hR7 ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hW8, hF8⟩
    g0_norm hW8
    g0_norm hF8
    simp only [Post.bind_ok']
    rw [hw] at hW8 hF8
    rw [b07, b17] at hW8
    simp [Ledger.Store.get_set, hRv] at hW8
    have hA8 := av_ag hA7 hF8 (by omega)
    have x8 : W m8 (M.wb + 32) = X := (av_Wo hF8 (by omega) (by omega)).trans x7
    repeat sx_step
    -- lr_bool(w + 1056)
    refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
    g0_norm hW9
    g0_norm hF9
    simp only [Post.bind_ok']
    rw [hw] at hW9 hF9
    rw [hW8] at hW9
    have hR9 := av_rel H hR8 hF9 (by omega)
    have hA9 := av_agf hA8 hF9 (by omega)
    have x9 : W m9 (M.wb + 32) = X := (av_Wf hF9 (by omega)).trans x8
    have z9 : W m9 M.wb = 0 := (av_z hA9).trans z1
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW9, z9]
    by_cases hb : R = 0
    · rw [av_if_pos (av_eq1 (by simp [hb]))]
      repeat sx_step
      av_inv ⟨_, _, _, rfl, hR9, hA9, x9, by rw [av_if_pos ⟨hx, hb⟩]; rfl⟩
    · rw [av_if_neg (av_eq1' (by simp [hb]))]
      repeat sx_step
      av_inv ⟨_, _, _, rfl, hR9, hA9, x9, by rw [av_if_neg (fun h => hb h.2)]; rfl⟩
  rintro s ⟨m8, cr8, cv8, rfl, hR8, hA8, x8, hcv⟩
  clear hR7 hA7 x7 z7 b07 b17
  simp only [av_st]
  have z8 : W m8 M.wb = 0 := (av_z hA8).trans z1
  by_cases hc : X ≠ 0 ∧ R = 0
  · rw [av_if_pos hc] at hcv
    subst hcv
    rw [av_if_pos hc]
    have b08 : W m8 a.toNat = A0 := (av_arg0 hA8 hj1).trans b0
    have b18 : W m8 (a.toNat + 32) = A1 := (av_arg hA8 hj1 32 (by omega)).trans b1
    repeat sx_step
    -- get(w + 1056, key_sig_type, a, a + 32)
    refine (H.get _ _ _ _ _ _ hR8 ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hW9, hF9⟩
    g0_norm hW9
    g0_norm hF9
    simp only [Post.bind_ok']
    rw [hw] at hW9 hF9
    rw [b08, b18] at hW9
    simp [Ledger.Store.get_set, hG] at hW9
    have hA9 := av_ag hA8 hF9 (by omega)
    have x9 : W m9 (M.wb + 32) = X := (av_Wo hF9 (by omega) (by omega)).trans x8
    have z9 : W m9 M.wb = 0 := (av_z hA9).trans z1
    repeat sx_step
    -- put(out_sig, w, w, w + 1056)
    refine (H.put _ _ _ _ _ _ hR9 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hF10⟩
    simp only [Post.bind_ok']
    g0_norm hR10
    rw [hw, z9, hW9] at hR10
    have hA10 := Ag.keep hA9 hF10
    have z10 : W m10 M.wb = 0 := (av_z hA10).trans z1
    have b110 : W m10 (a.toNat + 32) = A1 := (av_arg hA10 hj1 32 (by omega)).trans b1
    have x10 : W m10 (M.wb + 32) = X := (W_congr fun x h1 h2 => hF10 x (Or.inl ⟨by omega, by omega⟩)).trans x9
    repeat sx_step
    -- put(out_addr, w, w, a + 32)
    refine (H.put _ _ _ _ _ _ hR10 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hF11⟩
    simp only [Post.bind_ok']
    g0_norm hR11
    rw [hw, z10, b110] at hR11
    have hA11 := Ag.keep hA10 hF11
    have z11 : W m11 M.wb = 0 := (av_z hA11).trans z1
    have x11 : W m11 (M.wb + 32) = X := (W_congr fun x h1 h2 => hF11 x (Or.inl ⟨by omega, by omega⟩)).trans x10
    repeat sx_step
    -- put(out_exp, w, w, w + 32)
    refine (H.put _ _ _ _ _ _ hR11 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m12, c12, rfl, hR12, hF12⟩
    simp only [Post.bind_ok']
    g0_norm hR12
    rw [hw, z11, x11] at hR12
    have hA12 := Ag.keep hA11 hF12
    have b012 : W m12 a.toNat = A0 := (av_arg0 hA12 hj1).trans b0
    have b112 : W m12 (a.toNat + 32) = A1 := (av_arg hA12 hj1 32 (by omega)).trans b1
    clear hR8 hR9 hR10 hR11 hA8 hA9 hA10 hA11 hF9 hF10 hF11 hF12 x8 x9 x10 x11 hW9
    repeat sx_step
    -- get(w + 1056, key_enforce, a, a + 32)
    refine (H.get _ _ _ _ _ _ hR12 ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨⟨r, rfl⟩, m13, c13, rfl, hR13, hW13, hF13⟩
    g0_norm hW13
    g0_norm hF13
    simp only [Post.bind_ok']
    rw [hw] at hW13 hF13
    rw [b012, b112] at hW13
    simp [Ledger.Store.get_set, hN] at hW13
    have hA13 := av_ag hA12 hF13 (by omega)
    repeat sx_step
    -- lr_bool(w + 1056)
    refine (lr_bool_spec M.bool M.iszero M.set _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m14, c14, rfl, hW14, hF14⟩
    g0_norm hW14
    g0_norm hF14
    simp only [Post.bind_ok']
    rw [hw] at hW14 hF14
    rw [hW13] at hW14
    have hR14 := av_rel H hR13 hF14 (by omega)
    have hA14 := av_agf hA13 hF14 (by omega)
    repeat sx_step
    -- lr_set(w + 1088, 1)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, m15, c15, rfl, hW15, hF15⟩
    g0_norm hW15
    g0_norm hF15
    simp only [Post.bind_ok']
    rw [hw] at hW15 hF15
    have hR15 := av_rel H hR14 hF15 (by omega)
    have hA15 := av_agf hA14 hF15 (by omega)
    have v15 : W m15 (M.wb + 1056) = if N = 0 then 0 else 1 := (av_Wf hF15 (by omega)).trans hW14
    have z15 : W m15 M.wb = 0 := (av_z hA15).trans z1
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · ak_side
    · ak_side
    · ak_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, v15, hW15]
    by_cases hn : N = 0
    · rw [av_if_neg (av_eq1' (by simp [hn]))]
      repeat sx_step
      -- put(out_bool, w, w, w)
      refine (H.put _ _ _ _ _ _ hR15 ?_ ?_).mono ?_
      · ak_side
      · intro _; g0_norm_goal; rw [hw, z15]; omega
      rintro o τ ⟨⟨r, rfl⟩, m16, c16, rfl, hR16, hF16⟩
      simp only [Post.bind_ok']
      g0_norm hR16
      rw [hw, z15] at hR16
      repeat sx_step
      refine ⟨0, m16, c16, rfl, rfl, ?_⟩
      simp only [Matches]
      refine ⟨by trivial, ?_⟩
      rw [av_if_neg (show ¬ N = 1 by omega)]
      exact hR16
    · have hn1 : N = 1 := by omega
      rw [av_if_pos (av_eq1 (by simp [hn]))]
      repeat sx_step
      -- lr_set(w + 1056, 1)
      refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
      · ak_side
      · ak_side
      rintro o τ ⟨rfl, m16, c16, rfl, hW16, hF16⟩
      g0_norm hW16
      g0_norm hF16
      simp only [Post.bind_ok']
      rw [hw] at hW16 hF16
      have hR16 := av_rel H hR15 hF16 (by omega)
      have hA16 := av_agf hA15 hF16 (by omega)
      have z16 : W m16 M.wb = 0 := (av_z hA16).trans z1
      repeat sx_step
      -- put(out_bool, w, w, w + 1056)
      refine (H.put _ _ _ _ _ _ hR16 ?_ ?_).mono ?_
      · ak_side
      · intro _; g0_norm_goal; rw [hw, hW16]; decide
      rintro o τ ⟨⟨r, rfl⟩, m17, c17, rfl, hR17, hF17⟩
      simp only [Post.bind_ok']
      g0_norm hR17
      rw [hw, z16, hW16] at hR17
      repeat sx_step
      refine ⟨0, m17, c17, rfl, rfl, ?_⟩
      simp only [Matches]
      refine ⟨by trivial, ?_⟩
      rw [av_if_pos hn1]
      exact hR17
  · rw [av_if_neg hc] at hcv
    subst hcv
    rw [av_if_neg hc]
    repeat sx_step
    -- put(out_sig, w, w, w)
    refine (H.put _ _ _ _ _ _ hR8 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hF9⟩
    simp only [Post.bind_ok']
    g0_norm hR9
    rw [hw, z8] at hR9
    have hA9 := Ag.keep hA8 hF9
    have z9 : W m9 M.wb = 0 := (av_z hA9).trans z1
    repeat sx_step
    -- put(out_addr, w, w, w)
    refine (H.put _ _ _ _ _ _ hR9 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hF10⟩
    simp only [Post.bind_ok']
    g0_norm hR10
    rw [hw, z9] at hR10
    have hA10 := Ag.keep hA9 hF10
    have z10 : W m10 M.wb = 0 := (av_z hA10).trans z1
    repeat sx_step
    -- put(out_exp, w, w, w)
    refine (H.put _ _ _ _ _ _ hR10 ?_ ?_).mono ?_
    · ak_side
    · ak_nb
    rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hF11⟩
    simp only [Post.bind_ok']
    g0_norm hR11
    rw [hw, z10] at hR11
    have hA11 := Ag.keep hA10 hF11
    have z11 : W m11 M.wb = 0 := (av_z hA11).trans z1
    repeat sx_step
    -- put(out_bool, w, w, w)
    refine (H.put _ _ _ _ _ _ hR11 ?_ ?_).mono ?_
    · ak_side
    · intro _; g0_norm_goal; rw [hw, z11]; omega
    rintro o τ ⟨⟨r, rfl⟩, m12, c12, rfl, hR12, hF12⟩
    simp only [Post.bind_ok']
    g0_norm hR12
    rw [hw, z11] at hR12
    repeat sx_step
    refine ⟨0, m12, c12, rfl, rfl, ?_⟩
    simp only [Matches]
    exact ⟨by trivial, hR12⟩

end Gen0.AK

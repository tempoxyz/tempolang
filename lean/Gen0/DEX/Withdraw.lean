/-
  gen0's stablecoin_dex_node withdraw refines its ledger op.
-/
import Gen0.DEX.Views

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

theorem cmpCode_eq_one (A B : Nat) : cmpCode A B = 1#64 ↔ A = B := by
  unfold cmpCode
  by_cases h : A < B
  · simp [h]; omega
  · by_cases h' : A = B <;> simp [h, h']

set_option maxHeartbeats 1000000 in
theorem withdraw_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_withdraw" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_withdraw (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.withdraw rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_withdraw]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have f1 : W m1 a.toNat = F0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hF]
  have g1 : W m1 (a.toNat + 32) = G0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hG]
  have k1 : W m1 (a.toNat + 64) = K0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hK]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, kept, w, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  generalize hKp : S.get (54, 0, 0) = KP at hW2
  repeat sx_step
  -- lr_set(w + 1088, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hA3 := Ag.word hA2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have kp3 : W m3 (M.wb + 1056) = KP := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) == 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, kp3, hW3]
  by_cases h1 : KP = 1
  case neg =>
    simp only [Nat.reducePow, Nat.reduceMul, BitVec.toNat_ofNat, Nat.reduceMod, Nat.add_zero, cmpCode_eq_one, h1,
      ite_false]
    repeat sx_step
    refine ⟨4, m3, c3, rfl, rfl, ?_⟩
    simp only [op_withdraw]
    dx_close
  simp only [Nat.reducePow, Nat.reduceMul, BitVec.toNat_ofNat, Nat.reduceMod, Nat.add_zero, cmpCode_eq_one, h1,
    ite_true]
  repeat sx_step
  -- get(w + 1056, balances, a, a + 32)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  rw [hA3.W (by dx_ag), hA3.W (by dx_ag), f1, g1] at hW4
  have hA4 := Ag.word hA3 hF4 (by omega)
  generalize hB : S.get (3, F0, G0) = B at hW4
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, hW4] at hW5
  rw [hw] at hF5
  have hA5 := Ag.word hA4 (fun x _ hx => hF5 x hx) (by omega)
  have hR5 : H.Rel m5 S := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have k5 : W m5 (a.toNat + 64) = K0 := by rw [hA5.W (by dx_ag), k1]
  repeat sx_step
  -- lr_cmp(w + 32, a + 64) != 0
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW5, k5]
  by_cases h2 : B < K0
  case pos =>
    simp only [cmpCode_eq_zero, h2, not_true_eq_false, ite_false, ite_true]
    repeat sx_step
    refine ⟨11, m5, c5, rfl, rfl, ?_⟩
    have h2' : ¬ K0 ≤ B := by omega
    simp only [op_withdraw]
    dx_close
  simp only [cmpCode_eq_zero, h2, not_false_eq_true, ite_false, ite_true]
  repeat sx_step
  -- get(w + 1056, balances, a, a + 32) again
  refine (H.get _ S _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw] at hW6 hF6
  rw [hA5.W (by dx_ag), hA5.W (by dx_ag), f1, g1, hB] at hW6
  have hA6 := Ag.word hA5 hF6 (by omega)
  repeat sx_step
  -- lr_copy(w + 64, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  g0_norm hW7
  g0_norm hF7
  simp only [Post.bind_ok']
  rw [hw, hW6] at hW7
  rw [hw] at hF7
  have hA7 := Ag.word hA6 (fun x _ hx => hF7 x hx) (by omega)
  have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have k7 : W m7 (a.toNat + 64) = K0 := by rw [hA7.W (by dx_ag), k1]
  repeat sx_step
  have hBlt : B < 2 ^ 256 := hW7 ▸ W_lt m7 _
  have h2' : K0 ≤ B := Nat.not_lt.mp h2
  -- lr_sub(w + 1056, w + 64, a + 64): no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hW8
  g0_norm hF8
  g0_norm_goal
  rw [hw, hW7, k7] at hW8
  rw [hw] at hF8
  rw [hw, hW7, k7]
  rw [sub_mod_of_le hBlt h2'] at hW8
  simp only [h2, decide_false]
  have hA8 := Ag.word hA7 (fun x _ hx => hF8 x hx) (by omega)
  have hR8 := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
  have f8 : W m8 a.toNat = F0 := by rw [hA8.W (by dx_ag), f1]
  have g8 : W m8 (a.toNat + 32) = G0 := by rw [hA8.W (by dx_ag), g1]
  generalize hD : B - K0 = D at hW8
  repeat sx_step
  -- put(balances, a, a + 32, w + 1056)
  refine (H.put _ S _ _ _ _ hR8 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hF9⟩
  simp only [Post.bind_ok']
  g0_norm hR9
  rw [hw, f8, g8, hW8] at hR9
  repeat sx_step
  refine ⟨0, m9, c9, rfl, rfl, ?_⟩
  simp only [op_withdraw]
  dx_close

end Gen0.DEX

/-
  gen0's tlg_tip20_core_mint refines tip20_core.tl's mint.
-/
import Gen0.Transfer

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

theorem lr_set_umax {m : Mem} {p : Nat}
    (h : W m p = (18446744073709551615#64 : Word).toNat + 2 ^ 64 * (18446744073709551615#64 : Word).toNat +
      2 ^ 128 * (18446744073709551615#64 : Word).toNat + 2 ^ 192 * (18446744073709551615#64 : Word).toNat) :
    W m p = UMAX := by rw [h]; rfl

theorem mint_refines {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb a.toNat 64)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 64) (hdisj : a.toNat + 64 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_mint" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_core opMint (argv σ.mem a.toNat) arrs S)) := by
  rw [mint_run]
  have hw := M.w_toNat
  have hwd : InData E M.wb 1152 := M.data
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  have A1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp [argv]
  rw [A0, A1]
  generalize hT : W σ.mem a.toNat = T
  generalize hV : W σ.mem (a.toNat + 32) = V
  have hA0 := Ag.refl (Own M.wb a.toNat 64) M.wb σ.mem
  apply sx_call M.mint rfl (by omega)
  simp only [g0_tlg_tip20_core_mint]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ (by dsimp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  -- get(w + 1056, invalid_recipient, a, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m1, c1, rfl, hR1, hW1, hF1⟩
  g0_norm hW1
  simp only [Post.bind_ok']
  have hA1 := Ag.word hA0 hF1 (by g0_side)
  rw [hw, hT, hz] at hW1
  have z1 : W m1 M.wb = 0 := by rw [hA1.W (by g0_ag), hz]
  repeat sx_step
  -- lr_cmp(w + 1056, w) == 1: the recipient is not invalid
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW1, z1, cmpCode_zero]
  by_cases h1 : S.get (4, T, 0) = 0
  case neg =>
    simp only [h1, ite_false, reduceCtorEq]
    repeat sx_step
    exact ⟨1, m1, c1, rfl, rfl, by simp [Matches, mintL, h1, errCode, hR1]⟩
  simp only [h1, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 2^256 - 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hW2' := lr_set_umax hW2
  have hA2 := Ag.word hA1 (fun x _ hx => hF2 x hx) (by omega)
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by g0_ag), hz]
  repeat sx_step
  -- get(w + 1088, total_supply, w, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR2
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, z2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 hF3 (by omega)
  have u3 : W m3 (M.wb + 1056) = UMAX := by
    rw [W_frame hF3 (by intro x hx1 hx2; simp only [Own]; omega) (by omega), hW2']
  have hts : S.get (2, 0, 0) < 2 ^ 256 := hW3 ▸ W_lt m3 _
  have hts' : S.get (2, 0, 0) ≤ UMAX := by simp only [UMAX]; omega
  repeat sx_step
  -- lr_sub(w + 1120, w + 1056, w + 1088): 2^256 - 1 - total_supply, borrowing nothing
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  g0_norm_goal
  rw [hw, u3, hW3] at hW4
  rw [hw] at hF4
  rw [hw, u3, hW3]
  rw [sub_mod_of_le (by simp only [UMAX]; omega) hts'] at hW4
  simp only [show ¬ UMAX < S.get (2, 0, 0) by omega, decide_false]
  have hA4 := Ag.word hA3 (fun x _ hx => hF4 x hx) (by omega)
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by g0_ag), hz]
  have v4 : W m4 (a.toNat + 32) = V := by rw [hA4.W (by g0_ag), hV]
  repeat sx_step
  -- lr_cmp(a + 32, w + 1120) != 2: the amount is at most 2^256 - 1 - total_supply
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4, v4]
  by_cases h2 : V ≤ UMAX - S.get (2, 0, 0)
  case neg =>
    simp only [cmpCode_ne_two, h2, ite_false]
    repeat sx_step
    exact ⟨3, m4, c4, rfl, rfl, by simp [Matches, mintL, h1, hts', h2, errCode, hR4]⟩
  simp only [cmpCode_ne_two, h2, ite_true]
  repeat sx_step
  -- get(w + 1056, supply_cap, w, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR4
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  simp only [Post.bind_ok']
  rw [hw, z4] at hW5
  have hA5 := Ag.word hA4 hF5 (by g0_side)
  have z5 : W m5 M.wb = 0 := by rw [hA5.W (by g0_ag), hz]
  repeat sx_step
  -- get(w + 1088, total_supply, w, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR5
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw, z5] at hW6
  rw [hw] at hF6
  have hA6 := Ag.word hA5 hF6 (by omega)
  have p6 : W m6 (M.wb + 1056) = S.get (3, 0, 0) := by
    rw [W_frame hF6 (by intro x hx1 hx2; simp only [Own]; omega) (by omega), hW5]
  repeat sx_step
  -- lr_sub(w + 1120, w + 1056, w + 1088): supply_cap - total_supply; a borrow is the ledger's underflow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hW7
  g0_norm hF7
  g0_norm_goal
  rw [hw, p6, hW6] at hW7
  rw [hw] at hF7
  rw [hw, p6, hW6]
  by_cases h3 : S.get (2, 0, 0) ≤ S.get (3, 0, 0)
  case neg =>
    simp only [show S.get (3, 0, 0) < S.get (2, 0, 0) by omega, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    exact ⟨LR_FAULT, m7, c7, rfl, rfl, by simp [Matches, mintL, h1, hts', h2, h3]⟩
  simp only [show ¬ S.get (3, 0, 0) < S.get (2, 0, 0) by omega, decide_false]
  have hcap : S.get (3, 0, 0) < 2 ^ 256 := hW5 ▸ W_lt m5 _
  rw [sub_mod_of_le hcap h3] at hW7
  have hA7 := Ag.word hA6 (fun x _ hx => hF7 x hx) (by omega)
  have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have z7 : W m7 M.wb = 0 := by rw [hA7.W (by g0_ag), hz]
  have v7 : W m7 (a.toNat + 32) = V := by rw [hA7.W (by g0_ag), hV]
  repeat sx_step
  -- lr_cmp(a + 32, w + 1120) != 2: the amount is at most supply_cap - total_supply
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW7, v7]
  by_cases h4 : V ≤ S.get (3, 0, 0) - S.get (2, 0, 0)
  case neg =>
    simp only [cmpCode_ne_two, h4, ite_false]
    repeat sx_step
    exact ⟨4, m7, c7, rfl, rfl, by simp [Matches, mintL, h1, hts', h2, h3, h4, errCode, hR7]⟩
  simp only [cmpCode_ne_two, h4, ite_true]
  repeat sx_step
  -- get(w + 1056, total_supply, w, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR7
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hW8, hF8⟩
  g0_norm hW8
  simp only [Post.bind_ok']
  rw [hw, z7] at hW8
  have hA8 := Ag.word hA7 hF8 (by g0_side)
  have v8 : W m8 (a.toNat + 32) = V := by rw [hA8.W (by g0_ag), hV]
  repeat sx_step
  -- lr_add(w + 1088, w + 1056, a + 32): total_supply + amount
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
  simp only [Post.bind_ok']
  g0_norm hW9
  g0_norm hF9
  g0_norm_goal
  rw [hw, hW8, v8] at hW9
  rw [hw] at hF9
  rw [hw, hW8, v8]
  by_cases h5 : S.get (2, 0, 0) + V < 2 ^ 256
  case neg =>
    simp only [show 2 ^ 256 ≤ S.get (2, 0, 0) + V by omega, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    refine ⟨LR_FAULT, m9, c9, rfl, rfl, ?_⟩
    simp only [Nat.reducePow] at h5
    simp [Matches, mintL, h1, hts', h2, h3, h4, h5]
  simp only [show ¬ 2 ^ 256 ≤ S.get (2, 0, 0) + V by omega, decide_false]
  rw [Nat.mod_eq_of_lt h5] at hW9
  have hA9 := Ag.word hA8 (fun x _ hx => hF9 x hx) (by omega)
  have hR9 : H.Rel m9 S := H.frame _ _ _ hR8 (fun x hx => hF9 x (by simp only [Own] at hx; omega))
  have z9 : W m9 M.wb = 0 := by rw [hA9.W (by g0_ag), hz]
  repeat sx_step
  -- put(total_supply, w, w, w + 1088)
  refine (H.put _ S _ _ _ _ ?_ ?_).mono ?_
  · exact hR9
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hF10⟩
  simp only [Post.bind_ok']
  g0_norm hR10
  rw [hw, z9, hW9] at hR10
  have hA10 := Ag.keep hA9 hF10
  have z10 : W m10 M.wb = 0 := by rw [hA10.W (by g0_ag), hz]
  have t10 : W m10 a.toNat = T := by rw [hA10.W (by g0_ag), hT]
  have v10 : W m10 (a.toNat + 32) = V := by rw [hA10.W (by g0_ag), hV]
  generalize hS1 : S.set (2, 0, 0) (S.get (2, 0, 0) + V) = S1 at hR10
  repeat sx_step
  -- get(w + 1056, balance, a, w)
  refine (H.get _ S1 _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR10
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hW11, hF11⟩
  g0_norm hW11
  simp only [Post.bind_ok']
  rw [hw, t10, z10] at hW11
  have hA11 := Ag.word hA10 hF11 (by g0_side)
  have v11 : W m11 (a.toNat + 32) = V := by rw [hA11.W (by g0_ag), hV]
  repeat sx_step
  -- lr_add(w + 1088, w + 1056, a + 32): the carry is the ledger's overflow
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
  simp only [Post.bind_ok']
  g0_norm hW12
  g0_norm hF12
  g0_norm_goal
  rw [hw, hW11, v11] at hW12
  rw [hw] at hF12
  rw [hw, hW11, v11]
  by_cases h6 : S1.get (0, T, 0) + V < 2 ^ 256
  case neg =>
    simp only [show 2 ^ 256 ≤ S1.get (0, T, 0) + V by omega, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    refine ⟨LR_FAULT, m12, c12, rfl, rfl, ?_⟩
    rw [← hS1] at h6
    simp only [Nat.reducePow] at h5 h6
    simp [Matches, mintL, h1, hts', h2, h3, h4, h5, h6]
  simp only [show ¬ 2 ^ 256 ≤ S1.get (0, T, 0) + V by omega, decide_false]
  rw [Nat.mod_eq_of_lt h6] at hW12
  have hA12 := Ag.word hA11 (fun x _ hx => hF12 x hx) (by omega)
  have hR12 : H.Rel m12 S1 := H.frame _ _ _ hR11 (fun x hx => hF12 x (by simp only [Own] at hx; omega))
  have z12 : W m12 M.wb = 0 := by rw [hA12.W (by g0_ag), hz]
  have t12 : W m12 a.toNat = T := by rw [hA12.W (by g0_ag), hT]
  repeat sx_step
  -- put(balance, a, w, w + 1088)
  refine (H.put _ S1 _ _ _ _ ?_ ?_).mono ?_
  · exact hR12
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m13, c13, rfl, hR13, hF13⟩
  simp only [Post.bind_ok']
  g0_norm hR13
  rw [hw, t12, z12, hW12] at hR13
  repeat sx_step
  refine ⟨0, m13, c13, rfl, rfl, ?_⟩
  rw [← hS1] at h6 hR13
  simp only [Nat.reducePow] at h5 h6
  simp [Matches, mintL, h1, hts', h2, h3, h4, h5, h6, hR13]

end Gen0

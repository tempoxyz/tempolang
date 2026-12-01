/-
  gen0's tlg_tip20_core_transfer_from refines tip20_core.tl's transfer_from.
-/
import Gen0.Mint

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

/-- lr_cmp(x, y) != 1 is x != y. -/
theorem cmpCode_ne_one (x y : Nat) : cmpCode x y ≠ 1#64 ↔ x ≠ y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

set_option maxHeartbeats 4000000 in
theorem transfer_from_refines {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb a.toNat 128)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 128) (hdisj : a.toNat + 128 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_transfer_from" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_core opTransferFrom (argv σ.mem a.toNat) arrs S)) := by
  rw [transfer_from_run]
  have hw := M.w_toNat
  have hwd : InData E M.wb 1152 := M.data
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  have A1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp [argv]
  have A2 : argv σ.mem a.toNat 2 = W σ.mem (a.toNat + 64) := by simp [argv]
  have A3 : argv σ.mem a.toNat 3 = W σ.mem (a.toNat + 96) := by simp [argv]
  rw [A0, A1, A2, A3]
  generalize hSP : W σ.mem a.toNat = SP
  generalize hF : W σ.mem (a.toNat + 32) = F
  generalize hT : W σ.mem (a.toNat + 64) = T
  generalize hV : W σ.mem (a.toNat + 96) = V
  have hA0 := Ag.refl (Own M.wb a.toNat 128) M.wb σ.mem
  apply sx_call M.transferFrom rfl (by omega)
  simp only [g0_tlg_tip20_core_transfer_from]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ (by dsimp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  -- get(w + 1056, invalid_recipient, a + 64, w)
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
  have sp1 : W m1 a.toNat = SP := by rw [hA1.W (by g0_ag), hSP]
  have f1 : W m1 (a.toNat + 32) = F := by rw [hA1.W (by g0_ag), hF]
  have v1 : W m1 (a.toNat + 96) = V := by rw [hA1.W (by g0_ag), hV]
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
    exact ⟨1, m1, c1, rfl, rfl, by simp [Matches, transferFromL, h1, errCode, hR1]⟩
  simp only [h1, ite_true]
  repeat sx_step
  -- get(w + 1056, allowance, a + 32, a)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR1
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  simp only [Post.bind_ok']
  have hA2 := Ag.word hA1 hF2 (by g0_side)
  rw [hw, f1, sp1] at hW2
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by g0_ag), hz]
  have sp2 : W m2 a.toNat = SP := by rw [hA2.W (by g0_ag), hSP]
  have f2 : W m2 (a.toNat + 32) = F := by rw [hA2.W (by g0_ag), hF]
  have v2 : W m2 (a.toNat + 96) = V := by rw [hA2.W (by g0_ag), hV]
  repeat sx_step
  -- lr_cmp(a + 96, w + 1056) != 2: the amount is at most the allowance
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, v2]
  by_cases h2 : V ≤ S.get (1, F, SP)
  case neg =>
    simp only [cmpCode_ne_two, h2, ite_false]
    repeat sx_step
    exact ⟨5, m2, c2, rfl, rfl, by simp [Matches, transferFromL, h1, h2, errCode, hR2]⟩
  simp only [cmpCode_ne_two, h2, ite_true]
  repeat sx_step
  -- get(w + 1056, balance, a + 32, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR2
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  simp only [Post.bind_ok']
  have hA3 := Ag.word hA2 hF3 (by g0_side)
  rw [hw, f2, z2] at hW3
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by g0_ag), hz]
  have sp3 : W m3 a.toNat = SP := by rw [hA3.W (by g0_ag), hSP]
  have f3 : W m3 (a.toNat + 32) = F := by rw [hA3.W (by g0_ag), hF]
  have v3 : W m3 (a.toNat + 96) = V := by rw [hA3.W (by g0_ag), hV]
  repeat sx_step
  -- lr_cmp(a + 96, w + 1056) != 2: the amount is at most the balance
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, v3]
  by_cases h3 : V ≤ S.get (0, F, 0)
  case neg =>
    simp only [cmpCode_ne_two, h3, ite_false]
    repeat sx_step
    exact ⟨2, m3, c3, rfl, rfl, by simp [Matches, transferFromL, h1, h2, h3, errCode, hR3]⟩
  simp only [cmpCode_ne_two, h3, ite_true]
  repeat sx_step
  -- get(w + 1056, allowance, a + 32, a)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR3
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  simp only [Post.bind_ok']
  have hA4 := Ag.word hA3 hF4 (by g0_side)
  rw [hw, f3, sp3] at hW4
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by g0_ag), hz]
  repeat sx_step
  -- lr_set(w + 1088, 2^256 - 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw] at hW5 hF5
  have hW5' := lr_set_umax hW5
  have hA5 := Ag.word hA4 (fun x _ hx => hF5 x hx) (by omega)
  have hR5 : H.Rel m5 S := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have al5 : W m5 (M.wb + 1056) = S.get (1, F, SP) := by
    rw [W_frame (O := Own M.wb a.toNat 128) (fun x _ hx => hF5 x hx) (by intro x hx1 hx2; simp only [Own]; omega) (by omega), hW4]
  have z5 : W m5 M.wb = 0 := by rw [hA5.W (by g0_ag), hz]
  have sp5 : W m5 a.toNat = SP := by rw [hA5.W (by g0_ag), hSP]
  have f5 : W m5 (a.toNat + 32) = F := by rw [hA5.W (by g0_ag), hF]
  have v5 : W m5 (a.toNat + 96) = V := by rw [hA5.W (by g0_ag), hV]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) != 1: the allowance is not unlimited
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, al5, hW5']
  by_cases h4 : S.get (1, F, SP) = UMAX
  case pos =>
    simp only [cmpCode_ne_one, h4, ne_eq, not_true_eq_false, ite_false]
    repeat sx_step
    obtain ⟨S1, hS1⟩ : ∃ S1, S1 = S := ⟨S, rfl⟩
    have hRt : H.Rel m5 S1 := hS1 ▸ hR5
    have hAt := hA5
    have zt := z5
    have ft := f5
    rw [← hS1] at h3
    rw [h4] at h2
    refine (H.get _ S1 _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · exact hRt
    · g0_side
    · g0_side
    · g0_side
    rintro o τ ⟨⟨r, rfl⟩, m20, c20, rfl, hR20, hW20, hF20⟩
    g0_norm hW20
    simp only [Post.bind_ok']
    rw [hw, ft, zt] at hW20
    have hA20 := Ag.word hAt hF20 (by g0_side)
    have v20 : W m20 (a.toNat + 96) = V := by rw [hA20.W (by g0_ag), hV]
    repeat sx_step
    -- lr_sub(w + 1088, w + 1056, a + 96): the borrow is the ledger's underflow
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · g0_side
    · g0_side
    · g0_side
    · g0_side
    rintro o τ ⟨rfl, m21, c21, rfl, hW21, hF21⟩
    simp only [Post.bind_ok']
    g0_norm hW21
    g0_norm hF21
    g0_norm_goal
    rw [hw, hW20, v20] at hW21
    rw [hw] at hF21
    rw [hw, hW20, v20]
    by_cases h5 : V ≤ S1.get (0, F, 0)
    case neg =>
      simp only [show S1.get (0, F, 0) < V by omega, decide_true, ite_true]
      repeat sx_step
      refine ⟨LR_FAULT, m21, c21, rfl, rfl, ?_⟩
      subst hS1
      first | (exfalso; omega) | simp [Matches, transferFromL, h1, h2, h3, h4, h5]
    simp only [show ¬ S1.get (0, F, 0) < V by omega, decide_false]
    have hb20 : S1.get (0, F, 0) < 2 ^ 256 := hW20 ▸ W_lt m20 _
    rw [sub_mod_of_le hb20 h5] at hW21
    have hA21 := Ag.word hA20 (fun x _ hx => hF21 x hx) (by omega)
    have hR21 : H.Rel m21 S1 := H.frame _ _ _ hR20 (fun x hx => hF21 x (by simp only [Own] at hx; omega))
    have z21 : W m21 M.wb = 0 := by rw [hA21.W (by g0_ag), hz]
    have f21 : W m21 (a.toNat + 32) = F := by rw [hA21.W (by g0_ag), hF]
    repeat sx_step
    -- put(balance, a + 32, w, w + 1088)
    refine (H.put _ S1 _ _ _ _ ?_ ?_).mono ?_
    · exact hR21
    · g0_side
    rintro o τ ⟨⟨r, rfl⟩, m22, c22, rfl, hR22, hF22⟩
    simp only [Post.bind_ok']
    g0_norm hR22
    rw [hw, f21, z21, hW21] at hR22
    have hA22 := Ag.keep hA21 hF22
    have z22 : W m22 M.wb = 0 := by rw [hA22.W (by g0_ag), hz]
    have t22 : W m22 (a.toNat + 64) = T := by rw [hA22.W (by g0_ag), hT]
    generalize hS2 : S1.set (0, F, 0) (S1.get (0, F, 0) - V) = S2 at hR22
    repeat sx_step
    refine (H.get _ S2 _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · exact hR22
    · g0_side
    · g0_side
    · g0_side
    rintro o τ ⟨⟨r, rfl⟩, m23, c23, rfl, hR23, hW23, hF23⟩
    g0_norm hW23
    simp only [Post.bind_ok']
    rw [hw, t22, z22] at hW23
    have hA23 := Ag.word hA22 hF23 (by g0_side)
    have v23 : W m23 (a.toNat + 96) = V := by rw [hA23.W (by g0_ag), hV]
    repeat sx_step
    -- lr_add(w + 1088, w + 1056, a + 96): the carry is the ledger's overflow
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · g0_side
    · g0_side
    · g0_side
    · g0_side
    rintro o τ ⟨rfl, m24, c24, rfl, hW24, hF24⟩
    simp only [Post.bind_ok']
    g0_norm hW24
    g0_norm hF24
    g0_norm_goal
    rw [hw, hW23, v23] at hW24
    rw [hw] at hF24
    rw [hw, hW23, v23]
    by_cases h6 : S2.get (0, T, 0) + V < 2 ^ 256
    case neg =>
      simp only [show 2 ^ 256 ≤ S2.get (0, T, 0) + V by omega, decide_true, ite_true]
      repeat sx_step
      refine ⟨LR_FAULT, m24, c24, rfl, rfl, ?_⟩
      subst hS2
      subst hS1
      simp only [Nat.reducePow] at h6
      simp [Matches, transferFromL, h1, h2, h3, h4, h5, h6]
    simp only [show ¬ 2 ^ 256 ≤ S2.get (0, T, 0) + V by omega, decide_false]
    rw [Nat.mod_eq_of_lt h6] at hW24
    have hA24 := Ag.word hA23 (fun x _ hx => hF24 x hx) (by omega)
    have hR24 : H.Rel m24 S2 := H.frame _ _ _ hR23 (fun x hx => hF24 x (by simp only [Own] at hx; omega))
    have z24 : W m24 M.wb = 0 := by rw [hA24.W (by g0_ag), hz]
    have t24 : W m24 (a.toNat + 64) = T := by rw [hA24.W (by g0_ag), hT]
    repeat sx_step
    -- put(balance, a + 64, w, w + 1088)
    refine (H.put _ S2 _ _ _ _ ?_ ?_).mono ?_
    · exact hR24
    · g0_side
    rintro o τ ⟨⟨r, rfl⟩, m25, c25, rfl, hR25, hF25⟩
    simp only [Post.bind_ok']
    g0_norm hR25
    rw [hw, t24, z24, hW24] at hR25
    repeat sx_step
    refine ⟨0, m25, c25, rfl, rfl, ?_⟩
    subst hS2
    subst hS1
    simp only [Nat.reducePow] at h6
    simp [Matches, transferFromL, h1, h2, h3, h4, h5, h6, hR25]

  simp only [cmpCode_ne_one, h4, ne_eq, not_false_eq_true, ite_true]
  repeat sx_step
  -- get(w + 1056, allowance, a + 32, a)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR5
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  simp only [Post.bind_ok']
  have hA6 := Ag.word hA5 hF6 (by g0_side)
  rw [hw, f5, sp5] at hW6
  have v6 : W m6 (a.toNat + 96) = V := by rw [hA6.W (by g0_ag), hV]
  repeat sx_step
  -- lr_sub(w + 1088, w + 1056, a + 96): borrows nothing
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
  rw [hw, hW6, v6] at hW7
  rw [hw] at hF7
  rw [hw, hW6, v6]
  have hb6 : S.get (1, F, SP) < 2 ^ 256 := hW6 ▸ W_lt m6 _
  rw [sub_mod_of_le hb6 h2] at hW7
  simp only [show ¬ S.get (1, F, SP) < V by omega, decide_false]
  have hA7 := Ag.word hA6 (fun x _ hx => hF7 x hx) (by omega)
  have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have z7 : W m7 M.wb = 0 := by rw [hA7.W (by g0_ag), hz]
  have sp7 : W m7 a.toNat = SP := by rw [hA7.W (by g0_ag), hSP]
  have f7 : W m7 (a.toNat + 32) = F := by rw [hA7.W (by g0_ag), hF]
  repeat sx_step
  -- put(allowance, a + 32, a, w + 1088)
  refine (H.put _ S _ _ _ _ ?_ ?_).mono ?_
  · exact hR7
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hR8
  rw [hw, f7, sp7, hW7] at hR8
  have hA8 := Ag.keep hA7 hF8
  have z8 : W m8 M.wb = 0 := by rw [hA8.W (by g0_ag), hz]
  have f8 : W m8 (a.toNat + 32) = F := by rw [hA8.W (by g0_ag), hF]
  generalize hS1 : S.set (1, F, SP) (S.get (1, F, SP) - V) = S1 at hR8
  repeat sx_step
  have hRt := hR8
  have hAt := hA8
  have zt := z8
  have ft := f8
  refine (H.get _ S1 _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hRt
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m20, c20, rfl, hR20, hW20, hF20⟩
  g0_norm hW20
  simp only [Post.bind_ok']
  rw [hw, ft, zt] at hW20
  have hA20 := Ag.word hAt hF20 (by g0_side)
  have v20 : W m20 (a.toNat + 96) = V := by rw [hA20.W (by g0_ag), hV]
  repeat sx_step
  -- lr_sub(w + 1088, w + 1056, a + 96): the borrow is the ledger's underflow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m21, c21, rfl, hW21, hF21⟩
  simp only [Post.bind_ok']
  g0_norm hW21
  g0_norm hF21
  g0_norm_goal
  rw [hw, hW20, v20] at hW21
  rw [hw] at hF21
  rw [hw, hW20, v20]
  by_cases h5 : V ≤ S1.get (0, F, 0)
  case neg =>
    simp only [show S1.get (0, F, 0) < V by omega, decide_true, ite_true]
    repeat sx_step
    refine ⟨LR_FAULT, m21, c21, rfl, rfl, ?_⟩
    subst hS1
    first | (exfalso; omega) | simp [Matches, transferFromL, h1, h2, h3, h4, h5]
  simp only [show ¬ S1.get (0, F, 0) < V by omega, decide_false]
  have hb20 : S1.get (0, F, 0) < 2 ^ 256 := hW20 ▸ W_lt m20 _
  rw [sub_mod_of_le hb20 h5] at hW21
  have hA21 := Ag.word hA20 (fun x _ hx => hF21 x hx) (by omega)
  have hR21 : H.Rel m21 S1 := H.frame _ _ _ hR20 (fun x hx => hF21 x (by simp only [Own] at hx; omega))
  have z21 : W m21 M.wb = 0 := by rw [hA21.W (by g0_ag), hz]
  have f21 : W m21 (a.toNat + 32) = F := by rw [hA21.W (by g0_ag), hF]
  repeat sx_step
  -- put(balance, a + 32, w, w + 1088)
  refine (H.put _ S1 _ _ _ _ ?_ ?_).mono ?_
  · exact hR21
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m22, c22, rfl, hR22, hF22⟩
  simp only [Post.bind_ok']
  g0_norm hR22
  rw [hw, f21, z21, hW21] at hR22
  have hA22 := Ag.keep hA21 hF22
  have z22 : W m22 M.wb = 0 := by rw [hA22.W (by g0_ag), hz]
  have t22 : W m22 (a.toNat + 64) = T := by rw [hA22.W (by g0_ag), hT]
  generalize hS2 : S1.set (0, F, 0) (S1.get (0, F, 0) - V) = S2 at hR22
  repeat sx_step
  refine (H.get _ S2 _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR22
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m23, c23, rfl, hR23, hW23, hF23⟩
  g0_norm hW23
  simp only [Post.bind_ok']
  rw [hw, t22, z22] at hW23
  have hA23 := Ag.word hA22 hF23 (by g0_side)
  have v23 : W m23 (a.toNat + 96) = V := by rw [hA23.W (by g0_ag), hV]
  repeat sx_step
  -- lr_add(w + 1088, w + 1056, a + 96): the carry is the ledger's overflow
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m24, c24, rfl, hW24, hF24⟩
  simp only [Post.bind_ok']
  g0_norm hW24
  g0_norm hF24
  g0_norm_goal
  rw [hw, hW23, v23] at hW24
  rw [hw] at hF24
  rw [hw, hW23, v23]
  by_cases h6 : S2.get (0, T, 0) + V < 2 ^ 256
  case neg =>
    simp only [show 2 ^ 256 ≤ S2.get (0, T, 0) + V by omega, decide_true, ite_true]
    repeat sx_step
    refine ⟨LR_FAULT, m24, c24, rfl, rfl, ?_⟩
    subst hS2
    subst hS1
    simp only [Nat.reducePow] at h6
    simp [Matches, transferFromL, h1, h2, h3, h4, h5, h6]
  simp only [show ¬ 2 ^ 256 ≤ S2.get (0, T, 0) + V by omega, decide_false]
  rw [Nat.mod_eq_of_lt h6] at hW24
  have hA24 := Ag.word hA23 (fun x _ hx => hF24 x hx) (by omega)
  have hR24 : H.Rel m24 S2 := H.frame _ _ _ hR23 (fun x hx => hF24 x (by simp only [Own] at hx; omega))
  have z24 : W m24 M.wb = 0 := by rw [hA24.W (by g0_ag), hz]
  have t24 : W m24 (a.toNat + 64) = T := by rw [hA24.W (by g0_ag), hT]
  repeat sx_step
  -- put(balance, a + 64, w, w + 1088)
  refine (H.put _ S2 _ _ _ _ ?_ ?_).mono ?_
  · exact hR24
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m25, c25, rfl, hR25, hF25⟩
  simp only [Post.bind_ok']
  g0_norm hR25
  rw [hw, t24, z24, hW24] at hR25
  repeat sx_step
  refine ⟨0, m25, c25, rfl, rfl, ?_⟩
  subst hS2
  subst hS1
  simp only [Nat.reducePow] at h6
  simp [Matches, transferFromL, h1, h2, h3, h4, h5, h6, hR25]

end Gen0

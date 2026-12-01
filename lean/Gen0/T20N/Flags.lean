/-
  gen0's tip20_node flag views and simple ops (is_paused, has_role, user_reward_info, approve, burn,
  burn_from) refine their ledger ops.
-/
import Gen0.T20N.Base

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

theorem is_paused_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_is_paused" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_is_paused (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.is_paused rfl (by omega)
  simp only [g0_tlg_tip20_node_is_paused]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, paused, w, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, z1] at hW2
  rw [hw] at hF2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  -- lr_cmp(w + 1056, w) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h1 : S.get (8, 0, 0) = 0
  case pos =>
    simp only [h1, ite_true]
    repeat sx_step
    -- put(out, w, w, w)
    refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
    simp only [Post.bind_ok']
    g0_norm hR3
    rw [hw, z2] at hR3
    repeat sx_step
    refine ⟨0, m3, c3, rfl, rfl, ?_⟩
    simp only [op_is_paused]
    n0_close
  simp only [h1, ite_false]
  repeat sx_step
  -- lr_set(w + 1088, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hA3 := Ag.word hA2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1088)
  refine (H.put _ S _ _ _ _ hR3 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [hw, z3, hW3] at hR4
  repeat sx_step
  refine ⟨0, m4, c4, rfl, rfl, ?_⟩
  simp only [op_is_paused]
  n0_close

theorem has_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_has_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_has_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hAC : W σ.mem (a.toNat) = AC
  generalize hRO : W σ.mem (a.toNat + 32) = RO
  apply sx_call F.has_role rfl (by omega)
  simp only [g0_tlg_tip20_node_has_role]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have f10 : W m1 (a.toNat) = AC := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hAC]
  have f11 : W m1 (a.toNat + 32) = RO := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hRO]
  repeat sx_step
  -- get(w + 1056, roles, a, a + 32)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, f10, f11] at hW2
  rw [hw] at hF2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  -- lr_cmp(w + 1056, w) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h1 : S.get (0, AC, RO) = 0
  case pos =>
    simp only [h1, ite_true]
    repeat sx_step
    -- put(out, w, w, w)
    refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
    simp only [Post.bind_ok']
    g0_norm hR3
    rw [hw, z2] at hR3
    repeat sx_step
    refine ⟨0, m3, c3, rfl, rfl, ?_⟩
    simp only [op_has_role]
    n0_close
  simp only [h1, ite_false]
  repeat sx_step
  -- lr_set(w + 1056, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hA3 := Ag.word hA2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR3 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [hw, z3, hW3] at hR4
  repeat sx_step
  refine ⟨0, m4, c4, rfl, rfl, ?_⟩
  simp only [op_has_role]
  n0_close

theorem approve_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_approve" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_approve (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hOW : W σ.mem (a.toNat) = OW
  generalize hSP : W σ.mem (a.toNat + 32) = SP
  generalize hAM : W σ.mem (a.toNat + 64) = AM
  apply sx_call F.approve rfl (by omega)
  simp only [g0_tlg_tip20_node_approve]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have f10 : W m1 (a.toNat) = OW := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hOW]
  have f11 : W m1 (a.toNat + 32) = SP := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hSP]
  have f12 : W m1 (a.toNat + 64) = AM := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hAM]
  repeat sx_step
  -- get(w + 1056, allowances, a, a + 32)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, f10, f11] at hW2
  rw [hw] at hF2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  have f20 : W m2 a.toNat = OW := by rw [hA2.W (by n0_ag), f10]
  have f21 : W m2 (a.toNat + 32) = SP := by rw [hA2.W (by n0_ag), f11]
  have f22 : W m2 (a.toNat + 64) = AM := by rw [hA2.W (by n0_ag), f12]
  repeat sx_step
  -- put(12, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  have hA3 := Ag.keep hA2 hF3
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
  have f30 : W m3 a.toNat = OW := by rw [hA3.W (by n0_ag), f10]
  have f31 : W m3 (a.toNat + 32) = SP := by rw [hA3.W (by n0_ag), f11]
  have f32 : W m3 (a.toNat + 64) = AM := by rw [hA3.W (by n0_ag), f12]
  repeat sx_step
  -- put(13, w, w, a + 64)
  refine (H.put _ _ _ _ _ _ hR3 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [hw, z3, f32] at hR4
  have hA4 := Ag.keep hA3 hF4
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by n0_ag), z1]
  have f40 : W m4 a.toNat = OW := by rw [hA4.W (by n0_ag), f10]
  have f41 : W m4 (a.toNat + 32) = SP := by rw [hA4.W (by n0_ag), f11]
  have f42 : W m4 (a.toNat + 64) = AM := by rw [hA4.W (by n0_ag), f12]
  repeat sx_step
  -- put(allowances, a, a + 32, a + 64)
  refine (H.put _ _ _ _ _ _ hR4 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [f40, f41, f42] at hR5
  have hA5 := Ag.keep hA4 hF5
  have z5 : W m5 M.wb = 0 := by rw [hA5.W (by n0_ag), z1]
  repeat sx_step
  -- lr_set(w + 1056, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw] at hW6 hF6
  have hA6 := Ag.word hA5 (fun x _ hx => hF6 x hx) (by omega)
  have hR6 := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have z6 : W m6 M.wb = 0 := by rw [hA6.W (by n0_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR6 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hR7
  rw [hw, z6, hW6] at hR7
  repeat sx_step
  refine ⟨0, m7, c7, rfl, rfl, ?_⟩
  simp only [op_approve]
  n0_close

theorem user_reward_info_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_user_reward_info" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_user_reward_info (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hAC : W σ.mem (a.toNat) = AC
  apply sx_call F.user_reward_info rfl (by omega)
  simp only [g0_tlg_tip20_node_user_reward_info]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have f10 : W m1 (a.toNat) = AC := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hAC]
  have f20 := f10
  have hR2 := hR1
  have z2 := z1
  have hA2 := hA1
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, f20, z2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
  have f30 : W m3 a.toNat = AC := by rw [hA3.W (by n0_ag), f10]
  repeat sx_step
  -- put(25, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR3 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [hw, z3, hW3] at hR4
  have hA4 := Ag.keep hA3 hF4
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by n0_ag), z1]
  have f40 : W m4 a.toNat = AC := by rw [hA4.W (by n0_ag), f10]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, f40, z4] at hW5
  rw [hw] at hF5
  have hA5 := Ag.word hA4 hF5 (by omega)
  have z5 : W m5 M.wb = 0 := by rw [hA5.W (by n0_ag), z1]
  have f50 : W m5 a.toNat = AC := by rw [hA5.W (by n0_ag), f10]
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw] at hF6
  have hA6 := Ag.word hA5 (fun x _ hx => hF6 x hx) (by omega)
  have hR6 := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have z6 : W m6 M.wb = 0 := by rw [hA6.W (by n0_ag), z1]
  have f60 : W m6 a.toNat = AC := by rw [hA6.W (by n0_ag), f10]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR6 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hW7, hF7⟩
  g0_norm hW7
  g0_norm hF7
  simp only [Post.bind_ok']
  rw [hw, f60, z6] at hW7
  rw [hw] at hF7
  have hA7 := Ag.word hA6 hF7 (by omega)
  have z7 : W m7 M.wb = 0 := by rw [hA7.W (by n0_ag), z1]
  have f70 : W m7 a.toNat = AC := by rw [hA7.W (by n0_ag), f10]
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hW8
  g0_norm hF8
  rw [hw] at hF8
  have hA8 := Ag.word hA7 (fun x _ hx => hF8 x hx) (by omega)
  have hR8 := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
  have z8 : W m8 M.wb = 0 := by rw [hA8.W (by n0_ag), z1]
  have f80 : W m8 a.toNat = AC := by rw [hA8.W (by n0_ag), f10]
  repeat sx_step
  refine ⟨0, m8, c8, rfl, rfl, ?_⟩
  simp only [op_user_reward_info]
  n0_close

theorem flags_c3 : cval 3 = 7827939756359045106484003464028499975400280143021696036101825111661675716898 := by
  simp [cval, cw]
theorem flags_c4 : cval 4 = 52484176552545237234391475310330438735944236775325080557236641740083958127790 := by
  simp [cval, cw]
theorem flags_c5 : cval 5 = 26218121730144811215848039491541554805459584461919609051829869396508267842087 := by
  simp [cval, cw]

theorem burn_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_burn" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_burn (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hSE : W σ.mem (a.toNat) = SE
  apply sx_call F.burn rfl (by omega)
  simp only [g0_tlg_tip20_node_burn]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have f10 : W m1 (a.toNat) = SE := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hSE]
  have k1a : W m1 (M.wb + 640) = cval 3 := by simpa using hC1 3 (by omega)
  have k1b : W m1 (M.wb + 640) = cval 3 := by simpa using hC1 3 (by omega)
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, z1] at hW2
  rw [hw] at hF2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  have f20 : W m2 a.toNat = SE := by rw [hA2.W (by n0_ag), f10]
  have k2a : W m2 (M.wb + 640) = cval 3 := by rw [hA2.W (by n0_ag), k1a]
  have k2b : W m2 (M.wb + 640) = cval 3 := by rw [hA2.W (by n0_ag), k1b]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases p30 : S.get (30, 0, 0) = 0
  case neg =>
    simp only [p30, ite_false, reduceCtorEq]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
    g0_norm hW3
    g0_norm hF3
    simp only [Post.bind_ok']
    rw [hw, f20, k2a, flags_c3] at hW3
    rw [hw] at hF3
    have hA3 := Ag.word hA2 hF3 (by omega)
    have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW3, z3, cmpCode_zero]
    by_cases hr : S.get (0, SE, 7827939756359045106484003464028499975400280143021696036101825111661675716898) = 0
    case pos =>
      simp only [hr, ite_true]
      repeat sx_step
      refine ⟨3, m3, c3, rfl, rfl, ?_⟩
      simp only [op_burn]
      n0_close
    simp only [hr, ite_false, reduceCtorEq]
    repeat sx_step
    refine (H.put _ _ _ _ _ _ hR3 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
    simp only [Post.bind_ok']
    g0_norm hR4
    rw [hw, z3] at hR4
    repeat sx_step
    refine ⟨0, m4, c4, rfl, rfl, ?_⟩
    simp only [op_burn]
    n0_close

  simp only [p30, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, z2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
  have f30 : W m3 a.toNat = SE := by rw [hA3.W (by n0_ag), f10]
  have k3a : W m3 (M.wb + 640) = cval 3 := by rw [hA3.W (by n0_ag), k1a]
  have k3b : W m3 (M.wb + 640) = cval 3 := by rw [hA3.W (by n0_ag), k1b]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, z3, cmpCode_zero]
  by_cases p8 : S.get (8, 0, 0) = 0
  case neg =>
    simp only [p8, ite_false, reduceCtorEq]
    repeat sx_step
    refine ⟨2, m3, c3, rfl, rfl, ?_⟩
    simp only [op_burn]
    n0_close
  simp only [p8, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, f30, k3a, flags_c3] at hW4
  rw [hw] at hF4
  have hA4 := Ag.word hA3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by n0_ag), z1]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4, z4, cmpCode_zero]
  by_cases hr : S.get (0, SE, 7827939756359045106484003464028499975400280143021696036101825111661675716898) = 0
  case pos =>
    simp only [hr, ite_true]
    repeat sx_step
    refine ⟨3, m4, c4, rfl, rfl, ?_⟩
    simp only [op_burn]
    n0_close
  simp only [hr, ite_false, reduceCtorEq]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR4 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [hw, z4] at hR5
  repeat sx_step
  refine ⟨0, m5, c5, rfl, rfl, ?_⟩
  simp only [op_burn]
  n0_close

theorem burn_from_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_burn_from" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_burn_from (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hSE : W σ.mem (a.toNat) = SE
  generalize hKD : W σ.mem (a.toNat + 96) = KD
  apply sx_call F.burn_from rfl (by omega)
  simp only [g0_tlg_tip20_node_burn_from]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have f10 : W m1 (a.toNat) = SE := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hSE]
  have f13 : W m1 (a.toNat + 96) = KD := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hKD]
  have k1a : W m1 (M.wb + 672) = cval 4 := by simpa using hC1 4 (by omega)
  have k1b : W m1 (M.wb + 704) = cval 5 := by simpa using hC1 5 (by omega)
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, f13, z1, cmpCode_zero]
  by_cases pk : KD = 0
  case neg =>
    simp only [pk, ite_false, reduceCtorEq]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
    g0_norm hW2
    g0_norm hF2
    simp only [Post.bind_ok']
    rw [hw, z1] at hW2
    rw [hw] at hF2
    have hA2 := Ag.word hA1 hF2 (by omega)
    have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
    have f20 : W m2 a.toNat = SE := by rw [hA2.W (by n0_ag), f10]
    have k2a : W m2 (M.wb + 672) = cval 4 := by rw [hA2.W (by n0_ag), k1a]
    have k2b : W m2 (M.wb + 704) = cval 5 := by rw [hA2.W (by n0_ag), k1b]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW2, z2, cmpCode_zero]
    by_cases p8 : S.get (8, 0, 0) = 0
    case neg =>
      simp only [p8, ite_false, reduceCtorEq]
      repeat sx_step
      refine ⟨2, m2, c2, rfl, rfl, ?_⟩
      simp only [op_burn_from]
      n0_close
    simp only [p8, ite_true]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
    g0_norm hW3
    g0_norm hF3
    simp only [Post.bind_ok']
    rw [hw, f20, k2b, flags_c5] at hW3
    rw [hw] at hF3
    have hA3 := Ag.word hA2 hF3 (by omega)
    have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW3, z3, cmpCode_zero]
    by_cases hr : S.get (0, SE, 26218121730144811215848039491541554805459584461919609051829869396508267842087) = 0
    case pos =>
      simp only [hr, ite_true]
      repeat sx_step
      refine ⟨3, m3, c3, rfl, rfl, ?_⟩
      simp only [op_burn_from]
      n0_close
    simp only [hr, ite_false, reduceCtorEq]
    repeat sx_step
    refine ⟨0, m3, c3, rfl, rfl, ?_⟩
    simp only [op_burn_from]
    n0_close

  simp only [pk, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, z1] at hW2
  rw [hw] at hF2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  have f20 : W m2 a.toNat = SE := by rw [hA2.W (by n0_ag), f10]
  have k2a : W m2 (M.wb + 672) = cval 4 := by rw [hA2.W (by n0_ag), k1a]
  have k2b : W m2 (M.wb + 704) = cval 5 := by rw [hA2.W (by n0_ag), k1b]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases p30 : S.get (30, 0, 0) = 0
  case neg =>
    simp only [p30, ite_false, reduceCtorEq]
    repeat sx_step
    refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
    g0_norm hW3
    g0_norm hF3
    simp only [Post.bind_ok']
    rw [hw, f20, k2a, flags_c4] at hW3
    rw [hw] at hF3
    have hA3 := Ag.word hA2 hF3 (by omega)
    have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW3, z3, cmpCode_zero]
    by_cases hr : S.get (0, SE, 52484176552545237234391475310330438735944236775325080557236641740083958127790) = 0
    case pos =>
      simp only [hr, ite_true]
      repeat sx_step
      refine ⟨3, m3, c3, rfl, rfl, ?_⟩
      simp only [op_burn_from]
      n0_close
    simp only [hr, ite_false, reduceCtorEq]
    repeat sx_step
    refine ⟨0, m3, c3, rfl, rfl, ?_⟩
    simp only [op_burn_from]
    n0_close

  simp only [p30, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, z2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by n0_ag), z1]
  have f30 : W m3 a.toNat = SE := by rw [hA3.W (by n0_ag), f10]
  have k3a : W m3 (M.wb + 672) = cval 4 := by rw [hA3.W (by n0_ag), k1a]
  have k3b : W m3 (M.wb + 704) = cval 5 := by rw [hA3.W (by n0_ag), k1b]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, z3, cmpCode_zero]
  by_cases p8 : S.get (8, 0, 0) = 0
  case neg =>
    simp only [p8, ite_false, reduceCtorEq]
    repeat sx_step
    refine ⟨2, m3, c3, rfl, rfl, ?_⟩
    simp only [op_burn_from]
    n0_close
  simp only [p8, ite_true]
  repeat sx_step
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, f30, k3a, flags_c4] at hW4
  rw [hw] at hF4
  have hA4 := Ag.word hA3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by n0_ag), z1]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4, z4, cmpCode_zero]
  by_cases hr : S.get (0, SE, 52484176552545237234391475310330438735944236775325080557236641740083958127790) = 0
  case pos =>
    simp only [hr, ite_true]
    repeat sx_step
    refine ⟨3, m4, c4, rfl, rfl, ?_⟩
    simp only [op_burn_from]
    n0_close
  simp only [hr, ite_false, reduceCtorEq]
  repeat sx_step
  refine ⟨0, m4, c4, rfl, rfl, ?_⟩
  simp only [op_burn_from]
  n0_close

end Gen0.T20N

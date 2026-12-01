/-
  gen0's tip20_node admin ops (set_role, renounce_role, set_role_admin, pause,
  unpause, set_supply_cap, set_next_quote) refine their ledger ops.
-/
import Gen0.T20N.Base

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

/-- lr_cmp(x, y) == 1 is x = y. -/
theorem admin_cmpCode_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

theorem renounce_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_renounce_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_renounce_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  apply sx_call F.renounce_role rfl (by omega)
  simp only [g0_tlg_tip20_node_renounce_role]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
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
  rw [hw, a01, a11] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by n0_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by n0_ag), a11]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h1 : S.get (0, A0, A1) = 0
  case pos =>
    simp only [h1, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m2, c2, rfl, rfl, ?_⟩
    simp only [op_renounce_role]
    n0_close
  simp only [h1, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  -- put(roles, a, a + 32, w)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, a02, a12] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_renounce_role]
  n0_close
theorem pause_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_pause" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_pause (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  apply sx_call F.pause rfl (by omega)
  simp only [g0_tlg_tip20_node_pause]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  have k1 : W m1 (M.wb + 576) = 8869852433380650728159551495298996872176142317753676298730017449461910266989 := by
    have := hC1 1 (by omega); simp only [Nat.add_assoc, Nat.reduceMul, Nat.reduceAdd] at this; rw [this]; rfl
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, k1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by n0_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by n0_ag), a11]
  have a22 : W m2 (a.toNat + 64) = A2 := by rw [hG2.W (by n0_ag), a21]
  have a32 : W m2 (a.toNat + 96) = A3 := by rw [hG2.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h1 : S.get (0, A0, 8869852433380650728159551495298996872176142317753676298730017449461910266989) = 0
  case pos =>
    simp only [h1, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m2, c2, rfl, rfl, ?_⟩
    simp only [op_pause]
    n0_close
  simp only [h1, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hW3' : W m3 (M.wb + 1056) = 1 := by simpa using hW3
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF3 x (by omega), z2]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR3 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [hw, z3, hW3'] at hR4
  repeat sx_step
  refine ⟨0, m4, c4, rfl, rfl, ?_⟩
  simp only [op_pause]
  n0_close

theorem unpause_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_unpause" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_unpause (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  apply sx_call F.unpause rfl (by omega)
  simp only [g0_tlg_tip20_node_unpause]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  have k1 : W m1 (M.wb + 608) = 17348906321488394533951696364807228209147389490132821613036366320581948970158 := by
    have := hC1 2 (by omega); simp only [Nat.add_assoc, Nat.reduceMul, Nat.reduceAdd] at this; rw [this]; rfl
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, k1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by n0_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by n0_ag), a11]
  have a22 : W m2 (a.toNat + 64) = A2 := by rw [hG2.W (by n0_ag), a21]
  have a32 : W m2 (a.toNat + 96) = A3 := by rw [hG2.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h2 : S.get (0, A0, 17348906321488394533951696364807228209147389490132821613036366320581948970158) = 0
  case pos =>
    simp only [h2, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m2, c2, rfl, rfl, ?_⟩
    simp only [op_unpause]
    n0_close
  simp only [h2, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_unpause]
  n0_close

theorem set_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_set_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_set_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  apply sx_call F.set_role rfl (by omega)
  simp only [g0_tlg_tip20_node_set_role]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a11, z1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by n0_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by n0_ag), a11]
  have a22 : W m2 (a.toNat + 64) = A2 := by rw [hG2.W (by n0_ag), a21]
  have a32 : W m2 (a.toNat + 96) = A3 := by rw [hG2.W (by n0_ag), a31]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, a02, hW2] at hW3
  rw [hw] at hF3
  have hG3 := Ag.word hG2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by n0_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by n0_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by n0_ag), a11]
  have a23 : W m3 (a.toNat + 64) = A2 := by rw [hG3.W (by n0_ag), a21]
  have a33 : W m3 (a.toNat + 96) = A3 := by rw [hG3.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, z3, cmpCode_zero]
  by_cases h3 : S.get (0, A0, S.get (1, A1, 0)) = 0
  case pos =>
    simp only [h3, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m3, c3, rfl, rfl, ?_⟩
    simp only [op_set_role]
    n0_close
  simp only [h3, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR3 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [a13, a23, a33] at hR4
  repeat sx_step
  refine ⟨0, m4, c4, rfl, rfl, ?_⟩
  simp only [op_set_role]
  n0_close

theorem set_role_admin_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_set_role_admin" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_set_role_admin (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  apply sx_call F.set_role_admin rfl (by omega)
  simp only [g0_tlg_tip20_node_set_role_admin]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a11, z1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by n0_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by n0_ag), a11]
  have a22 : W m2 (a.toNat + 64) = A2 := by rw [hG2.W (by n0_ag), a21]
  have a32 : W m2 (a.toNat + 96) = A3 := by rw [hG2.W (by n0_ag), a31]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, a02, hW2] at hW3
  rw [hw] at hF3
  have hG3 := Ag.word hG2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by n0_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by n0_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by n0_ag), a11]
  have a23 : W m3 (a.toNat + 64) = A2 := by rw [hG3.W (by n0_ag), a21]
  have a33 : W m3 (a.toNat + 96) = A3 := by rw [hG3.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, z3, cmpCode_zero]
  by_cases h3 : S.get (0, A0, S.get (1, A1, 0)) = 0
  case pos =>
    simp only [h3, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m3, c3, rfl, rfl, ?_⟩
    simp only [op_set_role_admin]
    n0_close
  simp only [h3, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR3 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hR4
  rw [hw, a13, z3, a23] at hR4
  repeat sx_step
  refine ⟨0, m4, c4, rfl, rfl, ?_⟩
  simp only [op_set_role_admin]
  n0_close

theorem set_supply_cap_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_set_supply_cap" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_set_supply_cap (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  apply sx_call F.set_supply_cap rfl (by omega)
  simp only [g0_tlg_tip20_node_set_supply_cap]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  have k1 : W m1 (M.wb + 736) = 0 := by
    have := hC1 6 (by omega); simp only [Nat.add_assoc, Nat.reduceMul, Nat.reduceAdd] at this; rw [this]; rfl
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, k1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by n0_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by n0_ag), a11]
  have a22 : W m2 (a.toNat + 64) = A2 := by rw [hG2.W (by n0_ag), a21]
  have a32 : W m2 (a.toNat + 96) = A3 := by rw [hG2.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h2 : S.get (0, A0, 0) = 0
  case pos =>
    simp only [h2, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m2, c2, rfl, rfl, ?_⟩
    simp only [op_set_supply_cap]
    n0_close
  simp only [h2, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, z2] at hW3
  rw [hw] at hF3
  have hG3 := Ag.word hG2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by n0_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by n0_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by n0_ag), a11]
  have a23 : W m3 (a.toNat + 64) = A2 := by rw [hG3.W (by n0_ag), a21]
  have a33 : W m3 (a.toNat + 96) = A3 := by rw [hG3.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, a13]
  by_cases h3 : S.get (4, 0, 0) ≤ A1
  case neg =>
    simp only [cmpCode_ne_zero, h3, ite_false]
    repeat sx_step
    refine ⟨4, m3, c3, rfl, rfl, ?_⟩
    simp only [op_set_supply_cap]
    n0_close
  simp only [cmpCode_ne_zero, h3, ite_true]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw] at hW4 hF4
  replace hW4 : W m4 (M.wb + 1056) = 340282366920938463463374607431768211455 := by simpa using hW4
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have hG4 := Ag.word hG3 (fun x _ hx => hF4 x hx) (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by n0_ag), z1]
  have a04 : W m4 a.toNat = A0 := by rw [hG4.W (by n0_ag), a01]
  have a14 : W m4 (a.toNat + 32) = A1 := by rw [hG4.W (by n0_ag), a11]
  have a24 : W m4 (a.toNat + 64) = A2 := by rw [hG4.W (by n0_ag), a21]
  have a34 : W m4 (a.toNat + 96) = A3 := by rw [hG4.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4, a14]
  by_cases h4 : A1 ≤ 340282366920938463463374607431768211455
  case neg =>
    simp only [cmpCode_ne_two, h4, ite_false]
    repeat sx_step
    refine ⟨5, m4, c4, rfl, rfl, ?_⟩
    simp only [op_set_supply_cap]
    n0_close
  simp only [cmpCode_ne_two, h4, ite_true]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR4 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [hw, z4, a14] at hR5
  repeat sx_step
  refine ⟨0, m5, c5, rfl, rfl, ?_⟩
  simp only [op_set_supply_cap]
  n0_close

theorem set_next_quote_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_set_next_quote" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_set_next_quote (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  apply sx_call F.set_next_quote rfl (by omega)
  simp only [g0_tlg_tip20_node_set_next_quote]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have a11 : W m1 (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a31 : W m1 (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  have k1 : W m1 (M.wb + 736) = 0 := by
    have := hC1 6 (by omega); simp only [Nat.add_assoc, Nat.reduceMul, Nat.reduceAdd] at this; rw [this]; rfl
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, k1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by n0_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by n0_ag), a11]
  have a22 : W m2 (a.toNat + 64) = A2 := by rw [hG2.W (by n0_ag), a21]
  have a32 : W m2 (a.toNat + 96) = A3 := by rw [hG2.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h2 : S.get (0, A0, 0) = 0
  case pos =>
    simp only [h2, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m2, c2, rfl, rfl, ?_⟩
    simp only [op_set_next_quote]
    n0_close
  simp only [h2, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, a12, z2] at hW3
  rw [hw] at hF3
  have hG3 := Ag.word hG2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by n0_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by n0_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by n0_ag), a11]
  have a23 : W m3 (a.toNat + 64) = A2 := by rw [hG3.W (by n0_ag), a21]
  have a33 : W m3 (a.toNat + 96) = A3 := by rw [hG3.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw] at hW4 hF4
  replace hW4 : W m4 (M.wb + 1088) = 1 := by simpa using hW4
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have hG4 := Ag.word hG3 (fun x _ hx => hF4 x hx) (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by n0_ag), z1]
  have a04 : W m4 a.toNat = A0 := by rw [hG4.W (by n0_ag), a01]
  have a14 : W m4 (a.toNat + 32) = A1 := by rw [hG4.W (by n0_ag), a11]
  have a24 : W m4 (a.toNat + 64) = A2 := by rw [hG4.W (by n0_ag), a21]
  have a34 : W m4 (a.toNat + 96) = A3 := by rw [hG4.W (by n0_ag), a31]
  have q4 : W m4 (M.wb + 1056) = S.get (19, A1, 0) := by
    rw [W_congr fun x h1 h2 => hF4 x (by omega), hW3]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, q4, hW4]
  simp only [admin_cmpCode_eq_one]
  by_cases h4 : S.get (19, A1, 0) = 1
  case neg =>
    simp only [h4, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨7, m4, c4, rfl, rfl, ?_⟩
    simp only [op_set_next_quote]
    n0_close
  simp only [h4, ite_false, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, z4] at hW5
  rw [hw] at hF5
  have hG5 := Ag.word hG4 hF5 (by omega)
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by n0_ag), z1]
  have a05 : W m5 a.toNat = A0 := by rw [hG5.W (by n0_ag), a01]
  have a15 : W m5 (a.toNat + 32) = A1 := by rw [hG5.W (by n0_ag), a11]
  have a25 : W m5 (a.toNat + 64) = A2 := by rw [hG5.W (by n0_ag), a21]
  have a35 : W m5 (a.toNat + 96) = A3 := by rw [hG5.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw] at hW6 hF6
  replace hW6 : W m6 (M.wb + 1088) = 1 := by simpa using hW6
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have hG6 := Ag.word hG5 (fun x _ hx => hF6 x hx) (by omega)
  have z6 : W m6 M.wb = 0 := by rw [hG6.W (by n0_ag), z1]
  have a06 : W m6 a.toNat = A0 := by rw [hG6.W (by n0_ag), a01]
  have a16 : W m6 (a.toNat + 32) = A1 := by rw [hG6.W (by n0_ag), a11]
  have a26 : W m6 (a.toNat + 64) = A2 := by rw [hG6.W (by n0_ag), a21]
  have a36 : W m6 (a.toNat + 96) = A3 := by rw [hG6.W (by n0_ag), a31]
  have q6 : W m6 (M.wb + 1056) = S.get (20, 0, 0) := by
    rw [W_congr fun x h1 h2 => hF6 x (by omega), hW5]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, q6, hW6]
  simp only [admin_cmpCode_eq_one]
  by_cases h6 : S.get (20, 0, 0) = 1
  case neg =>
    simp only [h6, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine (H.put _ S _ _ _ _ hR6 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hF7⟩
    simp only [Post.bind_ok']
    g0_norm hR7
    rw [hw, z6, a16] at hR7
    repeat sx_step
    refine ⟨0, m7, c7, rfl, rfl, ?_⟩
    simp only [op_set_next_quote]
    n0_close
  simp only [h6, ite_false, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR6 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hW7, hF7⟩
  g0_norm hW7
  g0_norm hF7
  simp only [Post.bind_ok']
  rw [hw, a16, z6] at hW7
  rw [hw] at hF7
  have hG7 := Ag.word hG6 hF7 (by omega)
  have z7 : W m7 M.wb = 0 := by rw [hG7.W (by n0_ag), z1]
  have a07 : W m7 a.toNat = A0 := by rw [hG7.W (by n0_ag), a01]
  have a17 : W m7 (a.toNat + 32) = A1 := by rw [hG7.W (by n0_ag), a11]
  have a27 : W m7 (a.toNat + 64) = A2 := by rw [hG7.W (by n0_ag), a21]
  have a37 : W m7 (a.toNat + 96) = A3 := by rw [hG7.W (by n0_ag), a31]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hW8
  g0_norm hF8
  rw [hw] at hW8 hF8
  replace hW8 : W m8 (M.wb + 1088) = 1 := by simpa using hW8
  have hR8 : H.Rel m8 S := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
  have hG8 := Ag.word hG7 (fun x _ hx => hF8 x hx) (by omega)
  have z8 : W m8 M.wb = 0 := by rw [hG8.W (by n0_ag), z1]
  have a08 : W m8 a.toNat = A0 := by rw [hG8.W (by n0_ag), a01]
  have a18 : W m8 (a.toNat + 32) = A1 := by rw [hG8.W (by n0_ag), a11]
  have a28 : W m8 (a.toNat + 64) = A2 := by rw [hG8.W (by n0_ag), a21]
  have a38 : W m8 (a.toNat + 96) = A3 := by rw [hG8.W (by n0_ag), a31]
  have q8 : W m8 (M.wb + 1056) = S.get (21, A1, 0) := by
    rw [W_congr fun x h1 h2 => hF8 x (by omega), hW7]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, q8, hW8]
  simp only [admin_cmpCode_eq_one]
  by_cases h8 : S.get (21, A1, 0) = 1
  case neg =>
    simp only [h8, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨7, m8, c8, rfl, rfl, ?_⟩
    simp only [op_set_next_quote]
    n0_close
  simp only [h8, ite_false, ite_true]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR8 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hF9⟩
  simp only [Post.bind_ok']
  g0_norm hR9
  rw [hw, z8, a18] at hR9
  repeat sx_step
  refine ⟨0, m9, c9, rfl, rfl, ?_⟩
  simp only [op_set_next_quote]
  n0_close

end Gen0.T20N

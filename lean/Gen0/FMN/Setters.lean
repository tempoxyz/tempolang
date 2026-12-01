/-
  gen0's fee_manager_node setters (set_user_token, set_validator_token, distribute_fees)
  refine their ledger ops.
-/
import Gen0.FMN.Base

set_option linter.unusedSimpArgs false

namespace Gen0.FMN
open Tl0

/-- lr_cmp(x, y) == 1 is x = y. -/
theorem setters_cmpCode_eq_one (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1]; omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2]

set_option maxHeartbeats 400000 in
theorem distribute_fees_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_distribute_fees" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_distribute_fees (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  apply sx_call F.distribute_fees rfl (by omega)
  simp only [g0_tlg_fee_manager_node_distribute_fees]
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
  -- get(w + 1056, dist_begin, a + 32, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a11, z1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by fm_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by fm_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by fm_ag), a11]
  repeat sx_step
  -- lr_set(w + 1088, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by fm_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by fm_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by fm_ag), a11]
  have w1056 : W m3 (M.wb + 1056) = S.get (15, A1, 0) := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  replace hW3 : W m3 (M.wb + 1088) = 1 := by simpa using hW3
  rw [hw, w1056, hW3]
  by_cases h1 : S.get (15, A1, 0) = 1
  case neg =>
    simp only [setters_cmpCode_eq_one, h1, ite_false]
    repeat sx_step
    refine ⟨9, m3, c3, rfl, rfl, ?_⟩
    simp only [op_distribute_fees]
    fm_close
  simp only [setters_cmpCode_eq_one, h1, ite_true]
  repeat sx_step
  -- get(w + 1056, collected_fees, a, a + 32)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, a03, a13] at hW4
  rw [hw] at hF4
  have hG4 := Ag.word hG3 hF4 (by omega)
  generalize hX : S.get (2, A0, A1) = X at hW4
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (Gen0.T20N.lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, hW4] at hW5
  rw [hw] at hF5
  have hG5 := Ag.word hG4 (fun x _ hx => hF5 x hx) (by omega)
  have hR5 : H.Rel m5 S := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by fm_ag), z1]
  have a05 : W m5 a.toNat = A0 := by rw [hG5.W (by fm_ag), a01]
  have a15 : W m5 (a.toNat + 32) = A1 := by rw [hG5.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW5, z5, cmpCode_zero]
  by_cases h2 : X = 0
  case pos =>
    simp only [h2, ite_true]
    repeat sx_step
    refine ⟨0, m5, c5, rfl, rfl, ?_⟩
    simp only [op_distribute_fees]
    fm_close
  simp only [h2, ite_false]
  repeat sx_step
  -- put(collected_fees, a, a + 32, w)
  refine (H.put _ S _ _ _ _ hR5 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hR6
  rw [hw, z5, a05, a15] at hR6
  have z6 : W m6 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF6 x (by simp only [Own]; omega), z5]
  have x6 : W m6 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF6 x (by simp only [Own]; omega), hW5]
  repeat sx_step
  -- put(pool, w, w, w + 32)
  refine (H.put _ _ _ _ _ _ hR6 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hR7
  rw [hw, z6, x6] at hR7
  repeat sx_step
  refine ⟨0, m7, c7, rfl, rfl, ?_⟩
  have h2' : 0 < X := Nat.pos_of_ne_zero h2
  simp only [op_distribute_fees]
  fm_close

set_option maxHeartbeats 400000 in
theorem set_validator_token_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_set_validator_token" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_set_validator_token (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  apply sx_call F.set_validator_token rfl (by omega)
  simp only [g0_tlg_fee_manager_node_set_validator_token]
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
  -- get(w + 1056, is_tip20, a + 32, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a11, z1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by fm_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by fm_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by fm_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by fm_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by fm_ag), a11]
  have v3 : W m3 (M.wb + 1056) = S.get (11, A1, 0) := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  replace hW3 : W m3 (M.wb + 1088) = 1 := by simpa using hW3
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v3, hW3]
  by_cases h1 : S.get (11, A1, 0) = 1
  case neg =>
    simp only [setters_cmpCode_eq_one, h1, ite_false]
    repeat sx_step
    refine ⟨1, m3, c3, rfl, rfl, ?_⟩
    simp only [op_set_validator_token]
    fm_close
  simp only [setters_cmpCode_eq_one, h1, ite_true]
  repeat sx_step
  -- get(w + 1056, step, a, w)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, a03, z3] at hW4
  rw [hw] at hF4
  have hG4 := Ag.word hG3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by fm_ag), z1]
  have a04 : W m4 a.toNat = A0 := by rw [hG4.W (by fm_ag), a01]
  have a14 : W m4 (a.toNat + 32) = A1 := by rw [hG4.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4, z4]
  by_cases h2 : S.get (13, A0, 0) = 0
  case neg =>
    simp only [setters_cmpCode_eq_one, h2, ite_false]
    repeat sx_step
    refine ⟨3, m4, c4, rfl, rfl, ?_⟩
    simp only [op_set_validator_token]
    fm_close
  simp only [setters_cmpCode_eq_one, h2, ite_true]
  repeat sx_step
  -- get(w + 1056, is_usd, a + 32, w)
  refine (H.get _ S _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, a14, z4] at hW5
  rw [hw] at hF5
  have hG5 := Ag.word hG4 hF5 (by omega)
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by fm_ag), z1]
  have a05 : W m5 a.toNat = A0 := by rw [hG5.W (by fm_ag), a01]
  have a15 : W m5 (a.toNat + 32) = A1 := by rw [hG5.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw] at hW6 hF6
  have hG6 := Ag.word hG5 (fun x _ hx => hF6 x hx) (by omega)
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have z6 : W m6 M.wb = 0 := by rw [hG6.W (by fm_ag), z1]
  have a06 : W m6 a.toNat = A0 := by rw [hG6.W (by fm_ag), a01]
  have a16 : W m6 (a.toNat + 32) = A1 := by rw [hG6.W (by fm_ag), a11]
  have v6 : W m6 (M.wb + 1056) = S.get (12, A1, 0) := by rw [W_congr fun x h1 h2 => hF6 x (by omega), hW5]
  replace hW6 : W m6 (M.wb + 1088) = 1 := by simpa using hW6
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v6, hW6]
  by_cases h3 : S.get (12, A1, 0) = 1
  case neg =>
    simp only [setters_cmpCode_eq_one, h3, ite_false]
    repeat sx_step
    refine ⟨2, m6, c6, rfl, rfl, ?_⟩
    simp only [op_set_validator_token]
    fm_close
  simp only [setters_cmpCode_eq_one, h3, ite_true]
  repeat sx_step
  -- put(validator_tokens, a, w, a + 32)
  refine (H.put _ S _ _ _ _ hR6 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hR7
  rw [hw, z6, a06, a16] at hR7
  repeat sx_step
  refine ⟨0, m7, c7, rfl, rfl, ?_⟩
  simp only [op_set_validator_token]
  fm_close

set_option maxHeartbeats 400000 in
theorem set_user_token_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_set_user_token" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_set_user_token (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA0 : W σ.mem a.toNat = A0
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  apply sx_call F.set_user_token rfl (by omega)
  simp only [g0_tlg_fee_manager_node_set_user_token]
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
  -- get(w + 1056, is_tip20, a + 32, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a11, z1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by fm_ag), z1]
  have a02 : W m2 a.toNat = A0 := by rw [hG2.W (by fm_ag), a01]
  have a12 : W m2 (a.toNat + 32) = A1 := by rw [hG2.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by fm_ag), z1]
  have a03 : W m3 a.toNat = A0 := by rw [hG3.W (by fm_ag), a01]
  have a13 : W m3 (a.toNat + 32) = A1 := by rw [hG3.W (by fm_ag), a11]
  have v3 : W m3 (M.wb + 1056) = S.get (11, A1, 0) := by rw [W_congr fun x h1 h2 => hF3 x (by omega), hW2]
  replace hW3 : W m3 (M.wb + 1088) = 1 := by simpa using hW3
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v3, hW3]
  by_cases h1 : S.get (11, A1, 0) = 1
  case neg =>
    simp only [setters_cmpCode_eq_one, h1, ite_false]
    repeat sx_step
    refine ⟨1, m3, c3, rfl, rfl, ?_⟩
    simp only [op_set_user_token]
    fm_close
  simp only [setters_cmpCode_eq_one, h1, ite_true]
  repeat sx_step
  -- get(w + 1056, is_usd, a + 32, w)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, a13, z3] at hW4
  rw [hw] at hF4
  have hG4 := Ag.word hG3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by fm_ag), z1]
  have a04 : W m4 a.toNat = A0 := by rw [hG4.W (by fm_ag), a01]
  have a14 : W m4 (a.toNat + 32) = A1 := by rw [hG4.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw] at hW5 hF5
  have hG5 := Ag.word hG4 (fun x _ hx => hF5 x hx) (by omega)
  have hR5 : H.Rel m5 S := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by fm_ag), z1]
  have a05 : W m5 a.toNat = A0 := by rw [hG5.W (by fm_ag), a01]
  have a15 : W m5 (a.toNat + 32) = A1 := by rw [hG5.W (by fm_ag), a11]
  have v5 : W m5 (M.wb + 1056) = S.get (12, A1, 0) := by rw [W_congr fun x h1 h2 => hF5 x (by omega), hW4]
  replace hW5 : W m5 (M.wb + 1088) = 1 := by simpa using hW5
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v5, hW5]
  by_cases h2 : S.get (12, A1, 0) = 1
  case neg =>
    simp only [setters_cmpCode_eq_one, h2, ite_false]
    repeat sx_step
    refine ⟨2, m5, c5, rfl, rfl, ?_⟩
    simp only [op_set_user_token]
    fm_close
  simp only [setters_cmpCode_eq_one, h2, ite_true]
  repeat sx_step
  -- get(w + 1056, pre_t3, w, w)
  refine (H.get _ S _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw, z5] at hW6
  rw [hw] at hF6
  have hG6 := Ag.word hG5 hF6 (by omega)
  have z6 : W m6 M.wb = 0 := by rw [hG6.W (by fm_ag), z1]
  have a06 : W m6 a.toNat = A0 := by rw [hG6.W (by fm_ag), a01]
  have a16 : W m6 (a.toNat + 32) = A1 := by rw [hG6.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hW7
  g0_norm hF7
  rw [hw] at hW7 hF7
  have hG7 := Ag.word hG6 (fun x _ hx => hF7 x hx) (by omega)
  have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have z7 : W m7 M.wb = 0 := by rw [hG7.W (by fm_ag), z1]
  have a07 : W m7 a.toNat = A0 := by rw [hG7.W (by fm_ag), a01]
  have a17 : W m7 (a.toNat + 32) = A1 := by rw [hG7.W (by fm_ag), a11]
  have v7 : W m7 (M.wb + 1056) = S.get (16, 0, 0) := by rw [W_congr fun x h1 h2 => hF7 x (by omega), hW6]
  replace hW7 : W m7 (M.wb + 1088) = 1 := by simpa using hW7
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, v7, hW7]
  by_cases h3 : S.get (16, 0, 0) = 1
  case pos =>
    simp only [setters_cmpCode_eq_one, h3, ite_true]
    repeat sx_step
    -- put(user_tokens, a, w, a + 32)
    refine (H.put _ S _ _ _ _ hR7 ?_).mono ?_
    · fm_side
    rintro o τ ⟨⟨r, rfl⟩, p1, d1, rfl, hP1, hQ1⟩
    simp only [Post.bind_ok']
    g0_norm hP1
    rw [hw, z7, a07, a17] at hP1
    have y1 : W p1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hQ1 x (by simp only [Own]; omega), z7]
    repeat sx_step
    -- lr_set(w + 1056, 1)
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · fm_side
    · fm_side
    rintro o τ ⟨rfl, p2, d2, rfl, hV2, hQ2⟩
    simp only [Post.bind_ok']
    g0_norm hV2
    g0_norm hQ2
    rw [hw] at hV2 hQ2
    replace hV2 : W p2 (M.wb + 1056) = 1 := by simpa using hV2
    have hP2 := H.frame _ _ _ hP1 (fun x hx => hQ2 x (by simp only [Own] at hx; omega))
    have y2 : W p2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hQ2 x (by omega), y1]
    repeat sx_step
    -- put(pool, w, w, w + 1056)
    refine (H.put _ _ _ _ _ _ hP2 ?_).mono ?_
    · fm_side
    rintro o τ ⟨⟨r, rfl⟩, p3, d3, rfl, hP3, hQ3⟩
    simp only [Post.bind_ok']
    g0_norm hP3
    rw [hw, y2, hV2] at hP3
    repeat sx_step
    refine ⟨0, p3, d3, rfl, rfl, ?_⟩
    simp only [op_set_user_token]
    fm_close
  simp only [setters_cmpCode_eq_one, h3, ite_false]
  repeat sx_step
  -- get(w + 1056, user_tokens, a, w)
  refine (H.get _ S _ _ _ _ hR7 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hW8, hF8⟩
  g0_norm hW8
  g0_norm hF8
  simp only [Post.bind_ok']
  rw [hw, a07, z7] at hW8
  rw [hw] at hF8
  have hG8 := Ag.word hG7 hF8 (by omega)
  have z8 : W m8 M.wb = 0 := by rw [hG8.W (by fm_ag), z1]
  have a08 : W m8 a.toNat = A0 := by rw [hG8.W (by fm_ag), a01]
  have a18 : W m8 (a.toNat + 32) = A1 := by rw [hG8.W (by fm_ag), a11]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW8, a18]
  by_cases h4 : S.get (1, A0, 0) = A1
  case pos =>
    simp only [setters_cmpCode_eq_one, h4, ite_true]
    repeat sx_step
    -- put(pool, w, w, w)
    refine (H.put _ S _ _ _ _ hR8 ?_).mono ?_
    · fm_side
    rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hF9⟩
    simp only [Post.bind_ok']
    g0_norm hR9
    rw [hw, z8] at hR9
    repeat sx_step
    refine ⟨0, m9, c9, rfl, rfl, ?_⟩
    simp only [op_set_user_token]
    fm_close
  simp only [setters_cmpCode_eq_one, h4, ite_false]
  repeat sx_step
  -- put(user_tokens, a, w, a + 32)
  refine (H.put _ S _ _ _ _ hR8 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, p1, d1, rfl, hP1, hQ1⟩
  simp only [Post.bind_ok']
  g0_norm hP1
  rw [hw, z8, a08, a18] at hP1
  have y1 : W p1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hQ1 x (by simp only [Own]; omega), z8]
  repeat sx_step
  -- lr_set(w + 1056, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, p2, d2, rfl, hV2, hQ2⟩
  simp only [Post.bind_ok']
  g0_norm hV2
  g0_norm hQ2
  rw [hw] at hV2 hQ2
  replace hV2 : W p2 (M.wb + 1056) = 1 := by simpa using hV2
  have hP2 := H.frame _ _ _ hP1 (fun x hx => hQ2 x (by simp only [Own] at hx; omega))
  have y2 : W p2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hQ2 x (by omega), y1]
  repeat sx_step
  -- put(pool, w, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hP2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, p3, d3, rfl, hP3, hQ3⟩
  simp only [Post.bind_ok']
  g0_norm hP3
  rw [hw, y2, hV2] at hP3
  repeat sx_step
  refine ⟨0, p3, d3, rfl, rfl, ?_⟩
  simp only [op_set_user_token]
  fm_close

end Gen0.FMN

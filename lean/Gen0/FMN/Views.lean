/-
  gen0's fee_manager_node constant views (m, n, scale, min_liquidity) and storage views (user_token,
  validator_token, collected_fee, pool, get_pool_id, get_pool, get_total_supply, liquidity_balance)
  refine their ledger ops.
-/
import Gen0.FMN.Base

set_option linter.unusedSimpArgs false

namespace Gen0.FMN
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

theorem m_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_m" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_m (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.m rfl (by omega)
  simp only [g0_tlg_fee_manager_node_m]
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
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_m]
  fm_close

theorem n_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_n" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_n (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.n rfl (by omega)
  simp only [g0_tlg_fee_manager_node_n]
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
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_n]
  fm_close

theorem scale_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_scale" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_scale (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.scale rfl (by omega)
  simp only [g0_tlg_fee_manager_node_scale]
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
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_scale]
  fm_close

theorem min_liquidity_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_min_liquidity" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_min_liquidity (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.min_liquidity rfl (by omega)
  simp only [g0_tlg_fee_manager_node_min_liquidity]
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
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_min_liquidity]
  fm_close

theorem user_token_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_user_token" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_user_token (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.user_token rfl (by omega)
  simp only [g0_tlg_fee_manager_node_user_token]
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
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, k1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_user_token]
  fm_close

set_option maxHeartbeats 400000 in
theorem validator_token_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_validator_token" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_validator_token (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.validator_token rfl (by omega)
  simp only [g0_tlg_fee_manager_node_validator_token]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- get(w + 1056, validator_tokens, a, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by fm_ag), z1]
  repeat sx_step
  -- put(out_addr, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  have hA3 := Ag.keep hA2 hF3
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by fm_ag), z1]
  repeat sx_step
  -- get(w + 1056, out_addr, w, w)
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  simp only [z3, Ledger.Store.get_set, ↓reduceIte] at hW4
  have hA4 := Ag.word hA3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by fm_ag), z1]
  repeat sx_step
  -- lr_cmp(w + 1056, w) == 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4, z4, cmpCode_zero]
  by_cases h1 : S.get (0, F0, 0) = 0
  case neg =>
    simp only [h1, ite_false]
    repeat sx_step
    refine ⟨0, m4, c4, rfl, rfl, ?_⟩
    simp only [op_validator_token]
    simp [Matches, errCode, Ledger.runOp, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_fee_manager_node, Ledger.W256, Gen0.argv, bind, Except.bind, Ledger.Store.get_set, *]
  simp only [h1, ite_true]
  repeat sx_step
  -- lr_set(w + 1088, PATH_USD)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw] at hW5 hF5
  have hR5 := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have z5 : W m5 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF5 x (by omega), z4]
  repeat sx_step
  -- put(out_addr, w, w, w + 1088)
  refine (H.put _ _ _ _ _ _ hR5 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hR6
  rw [hw, z5, hW5] at hR6
  simp only [h1, Nat.reducePow, Nat.reduceMul, Nat.reduceAdd, Nat.zero_add, Nat.add_zero, Nat.mul_zero] at hR6
  repeat sx_step
  refine ⟨0, m6, c6, rfl, rfl, ?_⟩
  simp only [op_validator_token]
  simp [Matches, errCode, Ledger.runOp, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_fee_manager_node, Ledger.W256, Gen0.argv, bind, Except.bind, Ledger.Store.get_set, *]

theorem collected_fee_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_collected_fee" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_collected_fee (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.collected_fee rfl (by omega)
  simp only [g0_tlg_fee_manager_node_collected_fee]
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
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, k1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_collected_fee]
  fm_close

theorem get_total_supply_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_get_total_supply" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_get_total_supply (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.get_total_supply rfl (by omega)
  simp only [g0_tlg_fee_manager_node_get_total_supply]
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
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, k1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_total_supply]
  fm_close

theorem liquidity_balance_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_liquidity_balance" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_liquidity_balance (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.liquidity_balance rfl (by omega)
  simp only [g0_tlg_fee_manager_node_liquidity_balance]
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
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, k1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_liquidity_balance]
  fm_close

theorem pool_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_pool" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_pool (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.pool rfl (by omega)
  simp only [g0_tlg_fee_manager_node_pool]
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
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, k1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  have hA3 := Ag.keep hA2 hF3
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by fm_ag), z1]
  have f3 : W m3 a.toNat = F0 := by rw [hA3.W (by fm_ag), f1]
  have k3 : W m3 (a.toNat + 64) = K0 := by rw [hA3.W (by fm_ag), k1]
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  simp only [f3, k3, z3] at hW4
  have hA4 := Ag.word hA3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR4 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [hw, z4, hW4] at hR5
  repeat sx_step
  refine ⟨0, m5, c5, rfl, rfl, ?_⟩
  simp only [op_pool]
  fm_close

theorem get_pool_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_get_pool" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_get_pool (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.get_pool rfl (by omega)
  simp only [g0_tlg_fee_manager_node_get_pool]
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
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, k1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  have hA3 := Ag.keep hA2 hF3
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by fm_ag), z1]
  have f3 : W m3 a.toNat = F0 := by rw [hA3.W (by fm_ag), f1]
  have k3 : W m3 (a.toNat + 64) = K0 := by rw [hA3.W (by fm_ag), k1]
  refine (H.get _ _ _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  simp only [f3, k3, z3] at hW4
  have hA4 := Ag.word hA3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by fm_ag), z1]
  repeat sx_step
  refine (H.put _ _ _ _ _ _ hR4 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [hw, z4, hW4] at hR5
  repeat sx_step
  refine ⟨0, m5, c5, rfl, rfl, ?_⟩
  simp only [op_get_pool]
  fm_close

theorem get_pool_id_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_get_pool_id" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_get_pool_id (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  generalize hK : W σ.mem (a.toNat + 64) = K0
  apply sx_call F.get_pool_id rfl (by omega)
  simp only [g0_tlg_fee_manager_node_get_pool_id]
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
  refine ⟨0, m1, σ.carry, rfl, rfl, ?_⟩
  simp only [op_get_pool_id]
  fm_close

end Gen0.FMN

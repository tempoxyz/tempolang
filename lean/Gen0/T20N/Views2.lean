/-
  gen0's tip20_node simple views, role constants, transfer and mint refine their ledger ops.
-/
import Gen0.T20N.Base

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

theorem allowance_of_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_allowance_of" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_allowance_of (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.allowance_of rfl (by omega)
  simp only [g0_tlg_tip20_node_allowance_of]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_allowance_of]
  n0_close

theorem get_total_supply_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_get_total_supply" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_get_total_supply (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.get_total_supply rfl (by omega)
  simp only [g0_tlg_tip20_node_get_total_supply]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_total_supply]
  n0_close

theorem get_supply_cap_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_get_supply_cap" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_get_supply_cap (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.get_supply_cap rfl (by omega)
  simp only [g0_tlg_tip20_node_get_supply_cap]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_supply_cap]
  n0_close

theorem nonces_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_nonces" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_nonces (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.nonces rfl (by omega)
  simp only [g0_tlg_tip20_node_nonces]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_nonces]
  n0_close

theorem get_role_admin_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_get_role_admin" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_get_role_admin (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.get_role_admin rfl (by omega)
  simp only [g0_tlg_tip20_node_get_role_admin]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_role_admin]
  n0_close

theorem get_global_reward_per_token_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_get_global_reward_per_token" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_get_global_reward_per_token (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.get_global_reward_per_token rfl (by omega)
  simp only [g0_tlg_tip20_node_get_global_reward_per_token]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_global_reward_per_token]
  n0_close

theorem get_opted_in_supply_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_get_opted_in_supply" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_get_opted_in_supply (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.get_opted_in_supply rfl (by omega)
  simp only [g0_tlg_tip20_node_get_opted_in_supply]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_get_opted_in_supply]
  n0_close

theorem transfer_policy_id_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_transfer_policy_id" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_transfer_policy_id (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.transfer_policy_id rfl (by omega)
  simp only [g0_tlg_tip20_node_transfer_policy_id]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by n0_ag), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_transfer_policy_id]
  n0_close

theorem decimals_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_decimals" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_decimals (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.decimals rfl (by omega)
  simp only [g0_tlg_tip20_node_decimals]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_decimals]
  n0_close

theorem pause_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_pause_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_pause_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.pause_role rfl (by omega)
  simp only [g0_tlg_tip20_node_pause_role]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_pause_role]
  n0_close

theorem unpause_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_unpause_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_unpause_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.unpause_role rfl (by omega)
  simp only [g0_tlg_tip20_node_unpause_role]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_unpause_role]
  n0_close

theorem issuer_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_issuer_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_issuer_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.issuer_role rfl (by omega)
  simp only [g0_tlg_tip20_node_issuer_role]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_issuer_role]
  n0_close

theorem burn_blocked_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_burn_blocked_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_burn_blocked_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.burn_blocked_role rfl (by omega)
  simp only [g0_tlg_tip20_node_burn_blocked_role]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_burn_blocked_role]
  n0_close

theorem burn_at_role_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_burn_at_role" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_burn_at_role (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.burn_at_role rfl (by omega)
  simp only [g0_tlg_tip20_node_burn_at_role]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_burn_at_role]
  n0_close

theorem transfer_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_transfer" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_transfer (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.transfer rfl (by omega)
  simp only [g0_tlg_tip20_node_transfer]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_transfer]
  n0_close

theorem mint_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_mint" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_mint (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.mint rfl (by omega)
  simp only [g0_tlg_tip20_node_mint]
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
  have hA1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  refine ⟨0, m1, σ.carry, rfl, rfl, ?_⟩
  simp only [op_mint]
  n0_close

end Gen0.T20N

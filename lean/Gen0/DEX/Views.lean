/-
  gen0's stablecoin_dex_node constant views (min_tick .. max_price) and storage views
  (get_next_order_id, balance_of, pair_key, book_key_for_index, storage_credits_of) refine their
  ledger ops.
-/
import Gen0.DEX.Base

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

theorem min_tick_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_min_tick" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_min_tick (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.min_tick rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_min_tick]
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
  -- lr_set(w + 1056, the constant)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_min_tick]
  dx_close

theorem max_tick_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_max_tick" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_max_tick (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.max_tick rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_max_tick]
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
  -- lr_set(w + 1056, the constant)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_max_tick]
  dx_close

theorem tick_spacing_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_tick_spacing" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_tick_spacing (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.tick_spacing rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_tick_spacing]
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
  -- lr_set(w + 1056, the constant)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_tick_spacing]
  dx_close

theorem price_scale_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_price_scale" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_price_scale (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.price_scale rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_price_scale]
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
  -- lr_set(w + 1056, the constant)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_price_scale]
  dx_close

theorem min_order_amount_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_min_order_amount" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_min_order_amount (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.min_order_amount rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_min_order_amount]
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
  -- lr_set(w + 1056, the constant)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_min_order_amount]
  dx_close

theorem min_price_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_min_price" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_min_price (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.min_price rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_min_price]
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
  -- lr_set(w + 1056, the constant)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_min_price]
  dx_close

theorem max_price_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_max_price" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_max_price (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.max_price rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_max_price]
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
  -- lr_set(w + 1056, the constant)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF2 x (by omega), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_max_price]
  dx_close

theorem balance_of_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_balance_of" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_balance_of (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  generalize hG : W σ.mem (a.toNat + 32) = G0
  apply sx_call F.balance_of rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_balance_of]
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
  -- get(w + 1056, the cell)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, g1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by dx_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_balance_of]
  dx_close

theorem storage_credits_of_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_storage_credits_of" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_storage_credits_of (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.storage_credits_of rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_storage_credits_of]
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
  -- get(w + 1056, the cell)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [f1, z1] at hW2
  have hA2 := Ag.word hA1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by dx_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR2 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, hW2] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_storage_credits_of]
  dx_close

theorem pair_key_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_pair_key" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_pair_key (argv σ.mem a.toNat) arrs S)) := by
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
  apply sx_call F.pair_key rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_pair_key]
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
  -- put(out_key, w, w, a + 64)
  refine (H.put _ S _ _ _ _ hR1 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z1, k1] at hR3
  repeat sx_step
  refine ⟨0, m3, c3, rfl, rfl, ?_⟩
  simp only [op_pair_key]
  dx_close

theorem cmpCode_eq_zero (A B : Nat) : cmpCode A B = 0#64 ↔ A < B := by
  unfold cmpCode
  by_cases h : A < B
  · simp [h]
  · by_cases h' : A = B <;> simp [h, h']

theorem get_next_order_id_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_get_next_order_id" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_next_order_id (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.get_next_order_id rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_get_next_order_id]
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
  -- get(w + 1056, 4, ...)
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
  generalize hX : S.get (4, 0, 0) = X at hW2
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, hW2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by dx_ag), z1]
  have f3 : W m3 a.toNat = F0 := by rw [hA3.W (by dx_ag), f1]
  repeat sx_step
  -- lr_cmp
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, z3, cmpCode_zero]
  by_cases h1 : X = 0
  case neg =>
    simp only [h1, ite_false]
    repeat sx_step
    -- put(out, w, w, w + 32)
    refine (H.put _ S _ _ _ _ hR3 ?_).mono ?_
    · dx_side
    rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hF4⟩
    simp only [Post.bind_ok']
    g0_norm hR4
    rw [hw, z3, hW3] at hR4
    repeat sx_step
    refine ⟨0, m4, c4, rfl, rfl, ?_⟩
    simp only [op_get_next_order_id]
    dx_close
  simp only [h1, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw] at hW4 hF4
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have z4 : W m4 M.wb = 0 := by rw [W_congr fun x h1 h2 => hF4 x (by omega), z3]
  repeat sx_step
  -- put(out, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR4 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [hw, z4, hW4] at hR5
  repeat sx_step
  refine ⟨0, m5, c5, rfl, rfl, ?_⟩
  simp only [op_get_next_order_id]
  dx_close

set_option maxHeartbeats 400000 in
theorem book_key_for_index_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_book_key_for_index" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_book_key_for_index (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hF : W σ.mem a.toNat = F0
  apply sx_call F.book_key_for_index rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_book_key_for_index]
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
  -- get(w + 1056, 5, ...)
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
  generalize hX : S.get (5, 0, 0) = X at hW2
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, hW2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hA3.W (by dx_ag), z1]
  have f3 : W m3 a.toNat = F0 := by rw [hA3.W (by dx_ag), f1]
  repeat sx_step
  -- lr_cmp
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW3, f3]
  by_cases h1 : F0 < X
  case neg =>
    simp only [cmpCode_eq_zero, h1, ite_false]
    repeat sx_step
    refine ⟨1, m3, c3, rfl, rfl, ?_⟩
    simp only [op_book_key_for_index]
    dx_close
  simp only [cmpCode_eq_zero, h1, ite_true]
  repeat sx_step
  -- get(w + 1056, book_keys, a, w)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  simp only [f3, z3] at hW4
  have hA4 := Ag.word hA3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hA4.W (by dx_ag), z1]
  repeat sx_step
  -- put(out_key, w, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR4 ?_).mono ?_
  · dx_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hR5
  rw [hw, z4, hW4] at hR5
  repeat sx_step
  refine ⟨0, m5, c5, rfl, rfl, ?_⟩
  simp only [op_book_key_for_index]
  dx_close

end Gen0.DEX

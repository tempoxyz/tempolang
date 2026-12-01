/-
  get_order (a rollback op of stablecoin_dex_node) refines its ledger op: OpPostRB.
-/
import Gen0.DEX.OrdKit

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Gen0.DEX
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

set_option maxHeartbeats 4000000 in
theorem get_order_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_stablecoin_dex_node_get_order" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_order (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hr : Ledger.runOp _ _ _ _ _ = r
  have hrun := hr.symm
  rw [ok_runOp] at hrun
  generalize hA0 : W σ.mem a.toNat = A0
  have hx0 : argv σ.mem a.toNat 0 = A0 := by simp only [argv, Nat.mul_zero, Nat.add_zero]; exact hA0
  generalize hc0 : ({ store := S, args := argv σ.mem a.toNat, locs := fun _ => 0, arrs, writes := 0 } : Ledger.Ctx) = c at hrun
  have hca : c.args = argv σ.mem a.toNat := by rw [← hc0]
  have hRc : H.Rel σ.mem c.store := by rw [← hc0]; exact hR
  clear hc0 hr
  simp only [op_get_order] at hrun
  apply sx_call F.get_order rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_get_order]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m c.store := H.frame _ _ _ hRc (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z : W m M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a0 : W m a.toNat = A0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  clear hX1 hC1 hF1 hA0 hz hI hRc
  repeat sx_step
  dx_put
  -- the pre_t8 block
  refine ok_joinN 4 (fun s => ∃ m cr cv c, s = ok_st σ M.w a cv m cr ∧ H.Rel m c.store ∧
      c.args = argv σ.mem a.toNat ∧
      r = okRes S (Rk c [Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 (op_get_order.body.drop 2)]) ∧
      W m M.wb = 0 ∧ W m a.toNat = A0) ?_ ?_
  · simp only [List.take]
    repeat sx_step
    dx_get v1056
    repeat sx_step
    dx_cmp
    by_cases h60 : c.store.get (60, 0, 0) = 0
    · simp only [ok_cmp1, h60, ite_true]
      rw [Rk_ite_t (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_copy v32
      repeat sx_step
      dx_set v1056
      repeat sx_step
      dx_iszero
      have hnz : ¬ ((452312848583266388373324160190187140051835877600158453279131187530910662656 : Nat) = 0) := by decide
      simp only [hnz, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
      repeat sx_step
      dx_div v1088
      rw [Rk_letL (V := c.store.get (8, A0, 0)) (by dx_ev)] at hrun
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_set v1088
      repeat sx_step
      dx_cmp
      by_cases h49 : c.store.get (49, 0, 0) ≤ 2
      · simp only [cmpCode_ne_two, h49, ite_true]
        rw [Rk_req_t (by dx_ev), Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
      · simp only [cmpCode_ne_two, h49, ite_false]
        rw [Rk_req_f (by dx_ev)] at hrun
        repeat sx_step
        dx_ret ⟨8, _, _, rfl, rfl, ok_rev "UnknownOrderVersion" hrun rfl hR⟩
    · simp only [ok_cmp1, h60, ite_false]
      rw [Rk_ite_f (by dx_ev), Rk_nil] at hrun
      repeat sx_step
      dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
  rintro s ⟨m, cr, cv, c, rfl, hR, hca, hrun, z, a0⟩
  simp only [List.drop, ok_st]
  simp only [op_get_order, List.drop] at hrun
  -- the layout: legacy, or V1/V2
  refine ok_joinN 4 (fun s => ∃ m cr cv c, s = ok_st σ M.w a cv m cr ∧ H.Rel m c.store ∧
      c.args = argv σ.mem a.toNat ∧
      r = okRes S (Rk c [Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 (op_get_order.body.drop 3)]) ∧
      W m M.wb = 0 ∧ W m a.toNat = A0) ?_ ?_
  · simp only [List.take]
    repeat sx_step
    dx_get v1056
    repeat sx_step
    dx_cmp
    by_cases h0 : c.store.get (49, 0, 0) = 0
    · simp only [ok_cmp1, h0, ite_true]
      rw [Rk_ite_t (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_cmp
      by_cases h52 : 0 < c.store.get (52, 0, 0)
      · simp only [ok_cmp2, h52, ite_true]
        rw [Rk_ite_t (by dx_ev)] at hrun
        repeat sx_step
        dx_set v1120
        repeat sx_step
        dx_put
        rw [Rk_nil] at hrun
        repeat sx_step
        dx_get v1088
        repeat sx_step
        dx_cmp
        by_cases h47 : 0 < c.store.get (47, 0, 0)
        · simp only [ok_cmp2, h47, ite_true]
          rw [Rk_ite_t (by dx_ev)] at hrun
          repeat sx_step
          dx_set v1120
          repeat sx_step
          dx_put
          rw [Rk_nil, Rk_nil] at hrun
          repeat sx_step
          dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
        · simp only [ok_cmp2, h47, ite_false]
          rw [Rk_ite_f (by dx_ev), Rk_nil, Rk_nil] at hrun
          repeat sx_step
          dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
      · simp only [ok_cmp2, h52, ite_false]
        rw [Rk_ite_f (by dx_ev), Rk_nil] at hrun
        repeat sx_step
        dx_get v1088
        repeat sx_step
        dx_cmp
        by_cases h47 : 0 < c.store.get (47, 0, 0)
        · simp only [ok_cmp2, h47, ite_true]
          rw [Rk_ite_t (by dx_ev)] at hrun
          repeat sx_step
          dx_set v1120
          repeat sx_step
          dx_put
          rw [Rk_nil, Rk_nil] at hrun
          repeat sx_step
          dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
        · simp only [ok_cmp2, h47, ite_false]
          rw [Rk_ite_f (by dx_ev), Rk_nil, Rk_nil] at hrun
          repeat sx_step
          dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
    · simp only [ok_cmp1, h0, ite_false]
      rw [Rk_ite_f (by dx_ev)] at hrun
      generalize hOUT : c.store.get (49, 0, 0) = OUT at v1056 h0
      have hout : c.store.get (49, 0, 0) = OUT := hOUT
      clear hOUT
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_put
      replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_copy v64
      rw [Rk_letL (V := c.store.get (20, A0, 0)) (by dx_ev)] at hrun
      generalize hMT : c.store.get (20, A0, 0) = MT at v64 hrun
      have hMTl : MT < 2 ^ 256 := by rw [← v64]; exact W_lt _ _
      have e1 : MT / 2 * 2 ≤ MT := Nat.div_mul_le_self MT 2
      have e2 : MT / 2 * 2 < Ledger.W256 := by simp only [Ledger.W256]; omega
      repeat sx_step
      dx_divc v1088
      repeat sx_step
      dx_mulc
      · simp only [Post.bind_ok', ne_eq, not_true_eq_false, ite_false]
        replace v1120 := hW
        clear hW hmul
        repeat sx_step
        dx_sub v1152
        rw [show decide (MT < MT / 2 * 2) = false by simp only [decide_eq_false_iff_not]; omega]
        simp only [Tl0.bool, ne_eq, not_true_eq_false, ite_false]
        replace v1152 : W m (M.wb + 1152) = MT - MT / 2 * 2 := by rw [v1152]; omega
        repeat sx_step
        dx_put
        replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
        repeat sx_step
        dx_divc v1088
        repeat sx_step
        dx_copy v96
        rw [Rk_letL (V := MT / 2) (by dx_ev)] at hrun
        generalize hFL : MT / 2 = FL at v96 hrun
        have hFLl : FL < 2 ^ 256 := by omega
        have e3 : FL / 2 * 2 ≤ FL := Nat.div_mul_le_self FL 2
        have e4 : FL / 2 * 2 < Ledger.W256 := by simp only [Ledger.W256]; omega
        repeat sx_step
        dx_divc v1088
        repeat sx_step
        dx_mulc
        · simp only [Post.bind_ok', ne_eq, not_true_eq_false, ite_false]
          replace v1120 := hW
          clear hW hmul
          repeat sx_step
          dx_sub v1152
          rw [show decide (FL < FL / 2 * 2) = false by simp only [decide_eq_false_iff_not]; omega]
          simp only [Tl0.bool, ne_eq, not_true_eq_false, ite_false]
          replace v1152 : W m (M.wb + 1152) = FL - FL / 2 * 2 := by rw [v1152]; omega
          repeat sx_step
          dx_put
          replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
          repeat sx_step
          dx_get v1088
          repeat sx_step
          dx_put
          replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
          repeat sx_step
          dx_get v1088
          repeat sx_step
          dx_put
          replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
          repeat sx_step
          dx_get v1088
          repeat sx_step
          dx_put
          replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
          repeat sx_step
          dx_get v1088
          repeat sx_step
          dx_put
          replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
          repeat sx_step
          dx_get v1088
          repeat sx_step
          dx_put
          replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
          repeat sx_step
          dx_get v1088
          repeat sx_step
          dx_put
          replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
          repeat sx_step
          dx_set v1088
          repeat sx_step
          dx_cmp
          by_cases h1 : OUT = 1
          · simp only [ok_cmp1, h1, ite_true]
            rw [Rk_ite_t (by dx_ev)] at hrun
            repeat sx_step
            dx_get v1088
            repeat sx_step
            dx_put
            rw [Rk_nil] at hrun
            repeat sx_step
            dx_put
            rw [Rk_nil] at hrun
            repeat sx_step
            dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
          · simp only [ok_cmp1, h1, ite_false]
            rw [Rk_ite_f (by dx_ev)] at hrun
            repeat sx_step
            dx_get v1088
            repeat sx_step
            dx_copy v128
            rw [Rk_letL (V := c.store.get (5, 0, 0)) (by dx_ev)] at hrun
            repeat sx_step
            dx_set v1088
            repeat sx_step
            dx_cmp
            by_cases hn : c.store.get (5, 0, 0) ≤ 4294967295
            · simp only [cmpCode_ne_two, hn, ite_true]
              rw [Rk_req_t (by dx_ev)] at hrun
              repeat sx_step
              dx_get v1088
              repeat sx_step
              dx_cmp
              by_cases hb : c.store.get (23, A0, 0) < c.store.get (5, 0, 0)
              · simp only [ok_cmp0, hb, ite_true]
                rw [Rk_req_t (by dx_ev)] at hrun
                repeat sx_step
                dx_get v1088
                repeat sx_step
                dx_get v1120
                repeat sx_step
                dx_put
                rw [Rk_nil] at hrun
                repeat sx_step
                dx_put
                rw [Rk_nil] at hrun
                repeat sx_step
                dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a0⟩
              · simp only [ok_cmp0, hb, ite_false]
                rw [Rk_req_f (by dx_ev)] at hrun
                repeat sx_step
                dx_ret ⟨1, _, _, rfl, rfl, ok_rev "PairDoesNotExist" hrun rfl hR⟩
            · simp only [cmpCode_ne_two, hn, ite_false]
              rw [Rk_req_f (by dx_ev)] at hrun
              repeat sx_step
              dx_ret ⟨4, _, _, rfl, rfl, ok_rev "Unreachable" hrun rfl hR⟩
        · exfalso
          simp only [Nat.reducePow] at hmul hFLl
          omega
      · exfalso
        simp only [Nat.reducePow] at hmul hMTl
        omega
  rintro s ⟨m, cr, cv, c, rfl, hR, hca, hrun, z, a0⟩
  simp only [List.drop, ok_st]
  simp only [op_get_order, List.drop] at hrun
  -- the tail: the maker and the id's range
  repeat sx_step
  dx_get v1056
  repeat sx_step
  dx_cmp
  by_cases hm : 0 < c.store.get (41, 0, 0)
  case neg =>
    simp only [ok_cmp2, hm, ite_false]
    rw [Rk_req_f (by dx_ev)] at hrun
    repeat sx_step
    dx_ret ⟨9, _, _, rfl, rfl, ok_rev "OrderDoesNotExist" hrun rfl hR⟩
  simp only [ok_cmp2, hm, ite_true]
  rw [Rk_req_t (by dx_ev)] at hrun
  repeat sx_step
  dx_get v1056
  repeat sx_step
  dx_copy v160
  rw [Rk_letL (V := c.store.get (4, 0, 0)) (by dx_ev)] at hrun
  repeat sx_step
  dx_cmp
  by_cases hnx : c.store.get (4, 0, 0) = 0
  · simp only [ok_cmp1, hnx, ite_true]
    rw [Rk_ite_t (by dx_ev)] at hrun
    repeat sx_step
    dx_get v1056
    repeat sx_step
    dx_cmp
    by_cases ho : c.store.get (49, 0, 0) = 0
    · simp only [ok_cmp1, ho, ite_true]
      rw [Rk_req_t (by dx_ev), Rk_nil, Rk_nil] at hrun
      repeat sx_step
      dx_ret ⟨0, _, _, rfl, rfl, ok_done hrun hR⟩
    · simp only [ok_cmp1, ho, ite_false]
      rw [Rk_req_f (by dx_ev)] at hrun
      repeat sx_step
      dx_ret ⟨9, _, _, rfl, rfl, ok_rev "OrderDoesNotExist" hrun rfl hR⟩
  · simp only [ok_cmp1, hnx, ite_false]
    rw [Rk_ite_f (by dx_ev)] at hrun
    repeat sx_step
    dx_get v1056
    repeat sx_step
    dx_cmp
    by_cases ho : c.store.get (49, 0, 0) < c.store.get (4, 0, 0)
    · simp only [ok_cmp0, ho, ite_true]
      rw [Rk_req_t (by dx_ev), Rk_nil, Rk_nil] at hrun
      repeat sx_step
      dx_ret ⟨0, _, _, rfl, rfl, ok_done hrun hR⟩
    · simp only [ok_cmp0, ho, ite_false]
      rw [Rk_req_f (by dx_ev)] at hrun
      repeat sx_step
      dx_ret ⟨9, _, _, rfl, rfl, ok_rev "OrderDoesNotExist" hrun rfl hR⟩

end Gen0.DEX

/-
  get_tick_level (a rollback op of stablecoin_dex_node) refines its ledger op: OpPostRB, on every
  run where the ledger's walk does not stop early. The spec's walk (Ledger.walkLoop) reverts with
  "walk" when it reaches a nonzero cursor with no fuel left (65536 turns) or with 16384 writes
  journaled; gen0's loop has no such limits (it runs up to 2^24 turns), so on those runs the two
  differ and the theorem assumes the ledger's outcome is not that revert (hwalk).
-/
import Gen0.DEX.OrdKit
import Gen0.Loop

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Gen0.DEX
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

/-- The walk's body in the spec's op. -/
def tlWalkBody : List Ledger.Stmt :=
  match op_get_tick_level.body with
  | [_, _, _, .walk _ _ _ _ b] => b
  | _ => []

/-- The walk's body as the ledger runs it. -/
def tlWalkF : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx :=
  fun c => Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 tlWalkBody c

/-- The code's loop body. -/
def tlCodeBody : List Stmt :=
  match g0_tlg_stablecoin_dex_node_get_tick_level.body with
  | [_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, .while _ _ b, _] => b
  | _ => []

theorem Rk_tlWalk {c : Ledger.Ctx} {Ks : List (Ledger.Ctx → Except Ledger.Stop Ledger.Ctx)} :
    Rk c (tlWalkF :: Ks) = Rk c (Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 tlWalkBody :: Ks) := rfl

theorem Rk_last_nil {u : Nat → Bool} {c : Ledger.Ctx} {K : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx} :
    Rk c [K, Ledger.execB u []] = Rk c [K] := by
  simp only [Rk]
  cases K c <;> simp [Rk, Ledger.execB]

/-- The loop's condition: a call compared with k, and a pure second operand. -/
theorem wp_land_call {E : Env} {g : String} {args : List Expr} {k : Word} {b : Expr} {σ : State} {Q : Post Word}
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call g vs) σ1 (Post.bind (fun va s =>
          if va = k then
            (match pe E b s with
             | some (bv, s2) => Q (.ok (Tl0.bool (bv != 0))) s2
             | none => False)
          else Q (.ok 0) s) Q)
      | none => False) :
    Wp E (.expr (.bin .land (.bin .eq (.call g args) (.num k)) b)) σ Q := by
  split at h
  case h_2 => exact h.elim
  rename_i vs σ1 ha
  rw [wp_fix]
  simp only [wpF, step, Tree.wpf]
  rw [wp_fix]
  simp only [wpF, step, Tree.wpf]
  rw [wp_callExpr, wp_args_pes ha]
  simp only [Post.bind]
  refine h.mono fun o s ho => ?_
  cases o with
  | ok va =>
    simp only [Post.bind] at ho ⊢
    rw [wp_expr_pe (e := .num k) (s := s) (s' := s) (v := k) rfl]
    simp only [Post.bind, Post.lift, binop_eq', Tree.wpf, Tl0.bool]
    by_cases hk : va = k
    · subst hk
      simp only [ite_true] at ho
      simp only [beq_self_eq_true, ite_true, reduceCtorEq, ite_false, Tree.wpf]
      split at ho
      case h_2 => exact ho.elim
      rename_i bv s2 hb
      have h10 : ¬ ((1 : Word) = 0) := by decide
      simp only [h10, ite_false, Tree.wpf]
      rw [wp_expr_pe hb]
      simpa only [Post.bind, Post.lift, Tree.wpf, Tl0.bool] using ho
    · simp only [hk, ite_false] at ho
      have : (va == k) = false := by simpa using hk
      simp only [this, Bool.false_eq_true, ite_false, ite_true, Tree.wpf, Post.lift]
      exact ho
  | stop x => exact ho


/-- A u128 spec state. -/
syntax "dx_u'" : tactic
macro_rules
  | `(tactic| dx_u') => `(tactic| (rw [u128_stablecoin_dex_node]; decide))

/-- The loop's invariant: with k fuel left, the code's counter j and the walk's fuel F add up, the
cursor word is the walk's cursor, and the ledger's run is the rest of the walk. -/
def tlInv {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat)) (σ : State)
    (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) (k : Nat) (s : State) : Prop :=
  ∃ (m : Mem) (cr : Bool) (cv j : Word) (c : Ledger.Ctx) (F : Nat), s = ok_st4 σ M.w a j cv m cr ∧
    H.Rel m c.store ∧ r = okRes S (Rk c [Ledger.walkLoop tlWalkF 4 39 true F (W m (a.toNat + 128))]) ∧
    W m M.wb = 0 ∧ k + j.toNat = 16777216 ∧ j.toNat + F = 65536

set_option maxHeartbeats 4000000 in
theorem tl_iter {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) (hA : Args M a.toNat)
    (hwalk : r.1 ≠ .stop (.revert "walk")) (hdep : σ.depth + 6 ≤ maxDepth) (k : Nat) (s : State)
    (hs : tlInv M H σ S r k s) :
    Wp E (.expr (.bin .land (.bin .eq (.call "lr_iszero" [.bin .add (.var "a") (.num 128#64)]) (.num 0#64))
        (.bin .lt (.var "j175") (.num 16777216#64)))) s
      (Post.bind (fun cv s1 =>
        if cv = 0 then Wp E (.stmts [.ret (some (.num 0#64))]) s1 (Post.leave σ (OpPostRB H σ r))
        else match (generalizing := false) k with
          | 0 => Post.leave σ (OpPostRB H σ r) (.stop (.trap .fuel)) s1
          | k + 1 => Wp E (.stmts tlCodeBody) s1
              (Post.loop s1.locals.length (fun s' => tlInv M H σ S r k s')
                (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPostRB H σ r)))
                  (Post.leave σ (OpPostRB H σ r)))))
        (Post.seq (fun s => Wp E (.stmts [.ret (some (.num 0#64))]) s (Post.leave σ (OpPostRB H σ r)))
          (Post.leave σ (OpPostRB H σ r)))) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  obtain ⟨m, cr, cv, j, c, Fu, rfl, hR, hrun, z, hk, hjF⟩ := hs
  simp only [ok_st4]
  generalize hv : W m (a.toNat + 128) = v at hrun
  have va128 : W m (a.toNat + 128) = v := hv
  clear hv
  apply wp_land_call
  sx_red
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · dx_side
  · dx_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  try g0_norm_goal
  dx_rw
  by_cases hv0 : v = 0
  · -- the walk ends: the ledger's run is done
    simp only [hv0, decide_true, Tl0.bool, ite_true, reduceCtorEq, ite_false, Post.bind_ok']
    rw [hv0, Rk_walk_stop] at hrun
    repeat sx_step
    dx_ret ⟨0, _, _, rfl, rfl, ok_done hrun hR⟩
  simp only [hv0, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ite_true]
  sx_red
  have hjlt : j.toNat < 16777216 := by omega
  have e1 : ((1 : Word) != 0) = true := by decide
  have e2 : ¬ ((1 : Word) = 0) := by decide
  split
  case isFalse h => exact absurd rfl h
  simp only [hjlt, decide_true, ite_true, e1, e2, ite_false]
  obtain ⟨k', rfl⟩ : ∃ k', k = k' + 1 := ⟨k - 1, by omega⟩
  by_cases hF : Fu = 0 ∨ Ledger.walkJournal ≤ c.writes
  · exfalso
    apply hwalk
    rw [hrun, Rk_walk_early hv0 hF]
    rfl
  obtain ⟨F', rfl⟩ : ∃ F', Fu = F' + 1 := ⟨Fu - 1, by omega⟩
  rw [Rk_walk_step hv0 (by omega), Rk_tlWalk] at hrun
  obtain ⟨c1, hc1⟩ : ∃ c1, c1 = { c with args := Ledger.upd c.args 4 v } := ⟨_, rfl⟩
  rw [← hc1] at hrun
  have hca : c1.args = Ledger.upd c.args 4 v := by rw [hc1]
  replace hR : H.Rel m c1.store := by rw [hc1]; exact hR
  clear hc1
  generalize hA4 : Ledger.upd c.args 4 v = A4 at hca
  have hA4v : A4 4 = v := by rw [← hA4]; simp [Ledger.upd]
  clear hA4
  simp only [tlWalkBody, op_get_tick_level] at hrun
  simp only [tlCodeBody, g0_tlg_stablecoin_dex_node_get_tick_level]
  sx_step
  dx_put
  -- from T8 the order's version
  refine ok_joinN 4 (fun s => ∃ m cr cv c, s = ok_st4 σ M.w a j cv m cr ∧ H.Rel m c.store ∧ c.args = A4 ∧
      r = okRes S (Rk c [Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 (tlWalkBody.drop 2), (fun c' => Ledger.walkLoop tlWalkF 4 39 true F' (c'.store.get (39, 0, 0)) c')]) ∧
      W m M.wb = 0 ∧ W m (a.toNat + 128) = v) ?_ ?_
  · simp only [List.take]
    repeat sx_step
    dx_get v1088
    repeat sx_step
    dx_cmp
    by_cases h60 : c.store.get (60, 0, 0) = 0
    · simp only [ok_cmp1, h60, ite_true]
      rw [Rk_ite_t (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_copy v32
      repeat sx_step
      dx_set v1088
      repeat sx_step
      dx_iszero
      have hnz : ¬ ((452312848583266388373324160190187140051835877600158453279131187530910662656 : Nat) = 0) := by decide
      simp only [hnz, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
      repeat sx_step
      dx_div v1120
      rw [Rk_letL (V := c.store.get (8, v, 0)) (by dx_ev)] at hrun
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1088
      repeat sx_step
      dx_set v1120
      repeat sx_step
      dx_cmp
      by_cases h49 : c.store.get (49, 0, 0) ≤ 2
      · simp only [cmpCode_ne_two, h49, ite_true]
        rw [Rk_req_t (by dx_ev), Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, va128⟩
      · simp only [cmpCode_ne_two, h49, ite_false]
        rw [Rk_req_f (by dx_ev)] at hrun
        repeat sx_step
        dx_ret ⟨8, _, _, rfl, rfl, ok_rev "UnknownOrderVersion" hrun rfl hR⟩
    · simp only [ok_cmp1, h60, ite_false]
      rw [Rk_ite_f (by dx_ev), Rk_nil] at hrun
      repeat sx_step
      dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, va128⟩
  rintro s ⟨m, cr, cv, c, rfl, hR, hca, hrun, z, va128⟩
  simp only [List.drop, ok_st4]
  simp only [tlWalkBody, op_get_tick_level, List.drop] at hrun
  -- the order's layout: legacy, or V1/V2
  refine ok_joinN 4 (fun s => ∃ m cr cv c, s = ok_st4 σ M.w a j cv m cr ∧ H.Rel m c.store ∧ c.args = A4 ∧
      r = okRes S (Rk c [Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 (tlWalkBody.drop 3), (fun c' => Ledger.walkLoop tlWalkF 4 39 true F' (c'.store.get (39, 0, 0)) c')]) ∧
      W m M.wb = 0 ∧ W m (a.toNat + 128) = v) ?_ ?_
  · simp only [List.take]
    repeat sx_step
    dx_get v1088
    repeat sx_step
    dx_cmp
    by_cases h0 : c.store.get (49, 0, 0) = 0
    · simp only [ok_cmp1, h0, ite_true]
      rw [Rk_ite_t (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_copy v64
      rw [Rk_letL (V := c.store.get (9, v, 0)) (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_copy v96
      rw [Rk_letL (V := c.store.get (10, v, 0)) (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_copy v128
      rw [Rk_letL (V := c.store.get (13, v, 0)) (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_hi128
      by_cases hh : 2 ^ 128 ≤ c.store.get (16, v, 0)
      · simp only [hh, decide_true, Tl0.bool, ite_true, ne_eq, reduceCtorEq, not_false_eq_true]
        have hrun2 : r = okRes S (.error .overflow) := by
          rw [hrun, Rk_set128_over (K0 := 0) (K1 := 0) (V := c.store.get (16, v, 0)) (by dx_u') (by dx_ev) (by dx_ev)
            (by dx_ev) (by simp only [Ledger.W128, Nat.reducePow] at *; omega)]
        repeat sx_step
        dx_ret ⟨_, _, _, rfl, rfl, ok_fault hrun2⟩
      simp only [hh, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
      repeat sx_step
      dx_put128
      rw [Rk_nil] at hrun
      repeat sx_step
      dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, va128⟩
    · simp only [ok_cmp1, h0, ite_false]
      rw [Rk_ite_f (by dx_ev)] at hrun
      generalize hOUT : c.store.get (49, 0, 0) = OUT at v1088 h0
      have hout : c.store.get (49, 0, 0) = OUT := hOUT
      clear hOUT
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_copy v160
      rw [Rk_letL (V := c.store.get (19, v, 0)) (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_put
      replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
      repeat sx_step
      dx_get v1120
      repeat sx_step
      dx_hi128
      by_cases hh : 2 ^ 128 ≤ c.store.get (27, v, 0)
      · simp only [hh, decide_true, Tl0.bool, ite_true, ne_eq, reduceCtorEq, not_false_eq_true]
        have hrun2 : r = okRes S (.error .overflow) := by
          rw [hrun, Rk_set128_over (K0 := 0) (K1 := 0) (V := c.store.get (27, v, 0)) (by dx_u') (by dx_ev) (by dx_ev)
            (by dx_ev) (by simp only [Ledger.W128, Nat.reducePow] at *; omega)]
        repeat sx_step
        dx_ret ⟨_, _, _, rfl, rfl, ok_fault hrun2⟩
      simp only [hh, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
      repeat sx_step
      dx_put128
      replace hout : c.store.get (49, 0, 0) = OUT := by rw [hst, Ledger.Store.get_set]; simpa using hout
      repeat sx_step
      dx_set v1120
      repeat sx_step
      dx_cmp
      by_cases h1 : OUT = 1
      · simp only [ok_cmp1, h1, ite_true]
        rw [Rk_ite_t (by dx_ev)] at hrun
        repeat sx_step
        dx_get v1120
        repeat sx_step
        dx_put
        rw [Rk_nil, Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, va128⟩
      · simp only [ok_cmp1, h1, ite_false]
        rw [Rk_ite_f (by dx_ev), Rk_nil, Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, va128⟩
  rintro s ⟨m, cr, cv, c, rfl, hR, hca, hrun, z, va128⟩
  simp only [List.drop, ok_st4]
  simp only [tlWalkBody, op_get_tick_level, List.drop] at hrun
  -- the running total, a checked u128 add
  repeat sx_step
  dx_get v1088
  repeat sx_step
  dx_set v1120
  repeat sx_step
  dx_get v1152
  repeat sx_step
  dx_sub v1184
  generalize hX40 : c.store.get (40, 0, 0) = X40 at *
  by_cases hu : X40 ≤ 340282366920938463463374607431768211455
  case neg =>
    have hlt : 340282366920938463463374607431768211455 < X40 := by omega
    simp only [hlt, decide_true, Tl0.bool, ite_true, ne_eq, reduceCtorEq, not_false_eq_true]
    have hrun2 : r = okRes S (.error .underflow) := by rw [hrun, Rk_req_err (e := .underflow) (by dx_ev)]
    repeat sx_step
    dx_ret ⟨_, _, _, rfl, rfl, ok_fault_u hrun2⟩
  have hnl : ¬ (340282366920938463463374607431768211455 < X40) := by omega
  simp only [hnl, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
  replace v1184 : W m (M.wb + 1184) = 340282366920938463463374607431768211455 - X40 := by rw [v1184]; omega
  repeat sx_step
  dx_cmp
  generalize hX44 : c.store.get (44, 0, 0) = X44 at *
  by_cases hle : X44 ≤ 340282366920938463463374607431768211455 - X40
  case neg =>
    simp only [cmpCode_ne_two, hle, ite_false]
    rw [Rk_req_f (by dx_ev)] at hrun
    repeat sx_step
    dx_ret ⟨10, _, _, rfl, rfl, ok_rev "UnderOverflow" hrun rfl hR⟩
  simp only [cmpCode_ne_two, hle, ite_true]
  rw [Rk_req_t (by dx_ev)] at hrun
  repeat sx_step
  dx_get v1088
  rw [hX40] at v1088
  repeat sx_step
  dx_get v1120
  rw [hX44] at v1120
  repeat sx_step
  dx_add v1152
  have hc1 : ¬ (2 ^ 256 ≤ X40 + X44) := by simp only [Nat.reducePow]; omega
  simp only [hc1, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
  replace v1152 : W m (M.wb + 1152) = X40 + X44 := by rw [v1152]; simp only [Nat.reducePow]; omega
  have hs1 : X40 + X44 < Ledger.W256 := by simp only [Ledger.W256]; omega
  repeat sx_step
  dx_hi128
  have hc2 : ¬ (2 ^ 128 ≤ X40 + X44) := by simp only [Nat.reducePow]; omega
  simp only [hc2, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
  repeat sx_step
  dx_put128
  rw [Rk_nil] at hrun
  repeat sx_step
  dx_get v1088
  repeat sx_step
  dx_copy va128
  repeat sx_step
  have hj1' : (j + 1#64).toNat = j.toNat + 1 := by
    rw [BitVec.toNat_add]; simp only [BitVec.reduceToNat]; omega
  exact ⟨m, _, _, j + 1#64, c, F', rfl, hR, by rw [hrun, va128]; rfl, z, by omega, by omega⟩

set_option maxHeartbeats 4000000 in
theorem get_tick_level_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth)
    (hwalk : (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S).1 ≠
      .stop (.revert "walk")) :
    Wp E (.call "tlg_stablecoin_dex_node_get_tick_level" [a]) σ
      (OpPostRB H σ (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S)) := by
  have hA' := hA
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1216 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1216 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hr : Ledger.runOp _ _ _ _ _ = r at hwalk
  have hrun := hr.symm
  rw [ok_runOp] at hrun
  generalize hA1 : W σ.mem (a.toNat + 32) = A1
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA3 : W σ.mem (a.toNat + 96) = A3
  have hx1 : argv σ.mem a.toNat 1 = A1 := by simp only [argv]; exact hA1
  have hx2 : argv σ.mem a.toNat 2 = A2 := by simp only [argv]; exact hA2
  have hx3 : argv σ.mem a.toNat 3 = A3 := by simp only [argv]; exact hA3
  generalize hc0 : ({ store := S, args := argv σ.mem a.toNat, locs := fun _ => 0, arrs, writes := 0 } : Ledger.Ctx) = c at hrun
  have hca : c.args = argv σ.mem a.toNat := by rw [← hc0]
  have hRc : H.Rel σ.mem c.store := by rw [← hc0]; exact hR
  clear hc0 hr
  simp only [op_get_tick_level] at hrun
  apply sx_call F.get_tick_level rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_get_tick_level]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  replace hR : H.Rel m c.store := H.frame _ _ _ hRc (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z : W m M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a1 : W m (a.toNat + 32) = A1 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA1]
  have a2 : W m (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a3 : W m (a.toNat + 96) = A3 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA3]
  clear hX1 hC1 hF1 hA1 hA2 hA3 hz hI hRc
  sx_step
  -- the level's head and tail (and total before T12)
  refine ok_joinN 3 (fun s => ∃ m cr cv c, s = ok_st σ M.w a cv m cr ∧ H.Rel m c.store ∧
      c.args = argv σ.mem a.toNat ∧
      r = okRes S (Rk c [Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 (op_get_tick_level.body.drop 1)]) ∧
      W m M.wb = 0 ∧ W m (a.toNat + 32) = A1 ∧ W m (a.toNat + 96) = A3) ?_ ?_
  · simp only [List.take]
    repeat sx_step
    dx_cmp
    by_cases hb : 0 < A2
    · simp only [ok_cmp2, hb, ite_true]
      rw [Rk_ite_t (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_hi128
      by_cases hh : 2 ^ 128 ≤ c.store.get (30, A3, A1)
      · simp only [hh, decide_true, Tl0.bool, ite_true, ne_eq, reduceCtorEq, not_false_eq_true]
        have hrun2 : r = okRes S (.error .overflow) := by
          rw [hrun, Rk_set128_over (K0 := 0) (K1 := 0) (V := c.store.get (30, A3, A1)) (by dx_u') (by dx_ev) (by dx_ev)
            (by dx_ev) (by simp only [Ledger.W128, Nat.reducePow] at *; omega)]
        repeat sx_step
        dx_ret ⟨_, _, _, rfl, rfl, ok_fault hrun2⟩
      simp only [hh, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
      repeat sx_step
      dx_put128
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_set v1088
      repeat sx_step
      dx_cmp
      by_cases h61 : c.store.get (61, 0, 0) = 1
      · simp only [ok_cmp1, h61, ite_true]
        rw [Rk_ite_t (by dx_ev)] at hrun
        repeat sx_step
        dx_get v1056
        repeat sx_step
        dx_hi128
        by_cases hh2 : 2 ^ 128 ≤ c.store.get (32, A3, A1)
        · simp only [hh2, decide_true, Tl0.bool, ite_true, ne_eq, reduceCtorEq, not_false_eq_true]
          have hrun2 : r = okRes S (.error .overflow) := by
            rw [hrun, Rk_set128_over (K0 := 0) (K1 := 0) (V := c.store.get (32, A3, A1)) (by dx_u') (by dx_ev) (by dx_ev)
              (by dx_ev) (by simp only [Ledger.W128, Nat.reducePow] at *; omega)]
          repeat sx_step
          dx_ret ⟨_, _, _, rfl, rfl, ok_fault hrun2⟩
        simp only [hh2, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
        repeat sx_step
        dx_put128
        rw [Rk_nil, Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a1, a3⟩
      · simp only [ok_cmp1, h61, ite_false]
        rw [Rk_ite_f (by dx_ev), Rk_nil, Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a1, a3⟩
    · simp only [ok_cmp2, hb, ite_false]
      rw [Rk_ite_f (by dx_ev)] at hrun
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_hi128
      by_cases hh : 2 ^ 128 ≤ c.store.get (33, A3, A1)
      · simp only [hh, decide_true, Tl0.bool, ite_true, ne_eq, reduceCtorEq, not_false_eq_true]
        have hrun2 : r = okRes S (.error .overflow) := by
          rw [hrun, Rk_set128_over (K0 := 0) (K1 := 0) (V := c.store.get (33, A3, A1)) (by dx_u') (by dx_ev) (by dx_ev)
            (by dx_ev) (by simp only [Ledger.W128, Nat.reducePow] at *; omega)]
        repeat sx_step
        dx_ret ⟨_, _, _, rfl, rfl, ok_fault hrun2⟩
      simp only [hh, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
      repeat sx_step
      dx_put128
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_put
      repeat sx_step
      dx_get v1056
      repeat sx_step
      dx_set v1088
      repeat sx_step
      dx_cmp
      by_cases h61 : c.store.get (61, 0, 0) = 1
      · simp only [ok_cmp1, h61, ite_true]
        rw [Rk_ite_t (by dx_ev)] at hrun
        repeat sx_step
        dx_get v1056
        repeat sx_step
        dx_hi128
        by_cases hh2 : 2 ^ 128 ≤ c.store.get (35, A3, A1)
        · simp only [hh2, decide_true, Tl0.bool, ite_true, ne_eq, reduceCtorEq, not_false_eq_true]
          have hrun2 : r = okRes S (.error .overflow) := by
            rw [hrun, Rk_set128_over (K0 := 0) (K1 := 0) (V := c.store.get (35, A3, A1)) (by dx_u') (by dx_ev) (by dx_ev)
              (by dx_ev) (by simp only [Ledger.W128, Nat.reducePow] at *; omega)]
          repeat sx_step
          dx_ret ⟨_, _, _, rfl, rfl, ok_fault hrun2⟩
        simp only [hh2, decide_false, Tl0.bool, Bool.false_eq_true, ite_false, ne_eq, not_true_eq_false]
        repeat sx_step
        dx_put128
        rw [Rk_nil, Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a1, a3⟩
      · simp only [ok_cmp1, h61, ite_false]
        rw [Rk_ite_f (by dx_ev), Rk_nil, Rk_nil] at hrun
        repeat sx_step
        dx_inv ⟨m, _, _, c, rfl, hR, hca, by rw [hrun]; rfl, z, a1, a3⟩
  rintro s ⟨m, cr, cv, c, rfl, hR, hca, hrun, z, a1, a3⟩
  simp only [List.drop, ok_st]
  simp only [op_get_tick_level, List.drop] at hrun
  repeat sx_step
  dx_get v1056
  repeat sx_step
  dx_put
  -- before T12 the walk starts from no order, from T12 the total from 0
  refine ok_joinN 5 (fun s => ∃ m cr cv c, s = ok_st σ M.w a cv m cr ∧ H.Rel m c.store ∧
      r = okRes S (Rk c [Ledger.execB Ledger.Specs.stablecoin_dex_node.u128 (op_get_tick_level.body.drop 3)]) ∧
      W m M.wb = 0) ?_ ?_
  · simp only [List.take]
    repeat sx_step
    dx_get v1056
    repeat sx_step
    dx_set v1088
    repeat sx_step
    dx_cmp
    by_cases h61 : c.store.get (61, 0, 0) = 1
    · simp only [ok_cmp1, h61, ite_true]
      rw [Rk_ite_t (by dx_ev)] at hrun
      repeat sx_step
      dx_hi128
      simp only [Nat.reducePow, Nat.le_zero, Nat.reduceEqDiff, decide_false, Tl0.bool, Bool.false_eq_true, ite_false,
        ne_eq, not_true_eq_false]
      repeat sx_step
      dx_put128
      rw [Rk_nil] at hrun
      repeat sx_step
      dx_inv ⟨m, _, _, c, rfl, hR, by rw [hrun]; rfl, z⟩
    · simp only [ok_cmp1, h61, ite_false]
      rw [Rk_ite_f (by dx_ev)] at hrun
      repeat sx_step
      dx_hi128
      simp only [Nat.reducePow, Nat.le_zero, Nat.reduceEqDiff, decide_false, Tl0.bool, Bool.false_eq_true, ite_false,
        ne_eq, not_true_eq_false]
      repeat sx_step
      dx_put128
      rw [Rk_nil] at hrun
      repeat sx_step
      dx_inv ⟨m, _, _, c, rfl, hR, by rw [hrun]; rfl, z⟩
  rintro s ⟨m, cr, cv, c, rfl, hR, hrun, z⟩
  simp only [List.drop, ok_st]
  simp only [op_get_tick_level, List.drop] at hrun
  sx_step
  repeat sx_step
  dx_get v1056
  repeat sx_step
  dx_copy va128
  rw [Rk_walk (v := c.store.get (38, 0, 0)) (by dx_ev), Rk_last_nil] at hrun
  refine sx_while_inv (tlInv M H σ S r) ?_ (fun k s hs => tl_iter M F H σ S r hA' hwalk hdep k s hs)
  exact ⟨m, _, _, 0, c, 65536, rfl, hR, by rw [hrun, va128]; rfl, z, rfl, rfl⟩

end Gen0.DEX

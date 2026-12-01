/-
  gen0's fee_manager_node AMM ops: rebalance_swap refines its ledger op. burn and mint (rollback ops)
  are not proved here: they revert after writing the store, where Matches asks for the store as before.
-/
import Gen0.FMN.Base

set_option linter.unusedSimpArgs false

namespace Gen0.FMN
open Tl0
open Gen0.T20N (lr_copy_spec lr_iszero_spec)

theorem amm_W_far {m m' : Mem} {d p : Nat} (hF : ∀ x, (x < d ∨ d + 32 ≤ x) → m' x = m x)
    (h : p + 32 ≤ d ∨ d + 32 ≤ p) : W m' p = W m p := W_congr fun x _ _ => hF x (by omega)

theorem amm_W_own {O : Nat → Prop} {m m' : Mem} {d p : Nat} (hF : ∀ x, O x → (x < d ∨ d + 32 ≤ x) → m' x = m x)
    (hO : ∀ x, p ≤ x → x < p + 32 → O x) (h : p + 32 ≤ d ∨ d + 32 ≤ p) : W m' p = W m p :=
  W_congr fun x h1 h2 => hF x (hO x h1 h2) (by omega)

theorem amm_W_keep {O : Nat → Prop} {m m' : Mem} {p : Nat} (hF : ∀ x, O x → m' x = m x)
    (hO : ∀ x, p ≤ x → x < p + 32 → O x) : W m' p = W m p :=
  W_congr fun x h1 h2 => hF x (hO x h1 h2)


/-- A fact kept out of omega's sight. -/
def amm_Opaque (p : Prop) : Prop := p

/-- The ledger's rebalance_swap past its first six checks. -/
theorem amm_rs_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (A2 A5 RV RU AIN : Nat)
    (hx2 : args 2 = A2) (hx5 : args 5 = A5) (hRV : S.get (4, A5, 0) = RV) (hRU : S.get (3, A5, 0) = RU)
    (hAIN : A2 * 9985 / 10000 + 1 = AIN) (h1 : ¬ A2 = 0)
    (h2 : A2 ≤ 11596603829475833292295541813589174547147720046634007415068360942204619893)
    (h3 : AIN ≤ 340282366920938463463374607431768211455) (h4 : A2 ≤ 340282366920938463463374607431768211455)
    (h6 : RV + AIN ≤ 340282366920938463463374607431768211455) :
    Ledger.runOp Ledger.Specs.fee_manager_node op_rebalance_swap args arrs S =
      if A2 ≤ RU then
        if S.get (17, A5, 0) ≤ RV + AIN then
          (.ok, ((S.set (4, A5, 0) (RV + AIN)).set (3, A5, 0) (RU - A2)).set (8, 0, 0) AIN)
        else (.stop (.revert "InsufficientLiquidity"), S)
      else (.stop (.revert "InvalidAmount"), S) := by
  have hmul : A2 * 9985 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
  have hin : A2 * 9985 / 10000 + 1 < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by
    omega
  have hinA : AIN < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
  have h5 : RV + AIN < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
  by_cases h7 : A2 ≤ RU
  · by_cases h8 : S.get (17, A5, 0) ≤ RV + AIN
    · simp [Ledger.runOp, op_rebalance_swap, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
        Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds, Ledger.upd, u128_fee_manager_node,
        Ledger.W256, bind, Except.bind, hx2, hx5, hRV, hRU, hAIN, h1, h2, h3, h4, h5, h6, h7, h8, hmul, hin, hinA, pure, Except.pure]
    · simp [Ledger.runOp, op_rebalance_swap, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
        Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds, Ledger.upd, u128_fee_manager_node,
        Ledger.W256, bind, Except.bind, hx2, hx5, hRV, hRU, hAIN, h1, h2, h3, h4, h5, h6, h7, h8, hmul, hin, hinA, pure, Except.pure]
  · simp [Ledger.runOp, op_rebalance_swap, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
      Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds, Ledger.upd, u128_fee_manager_node,
      Ledger.W256, bind, Except.bind, hx2, hx5, hRV, hRU, hAIN, h1, h2, h3, h4, h5, h6, h7, hmul, hin, hinA, pure, Except.pure]

set_option maxHeartbeats 4000000 in
theorem rebalance_swap_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_rebalance_swap" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node op_rebalance_swap (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1184 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1184 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  generalize hA2 : W σ.mem (a.toNat + 64) = A2
  generalize hA5 : W σ.mem (a.toNat + 160) = A5
  apply sx_call F.rebalance_swap rfl (by omega)
  simp only [g0_tlg_fee_manager_node_rebalance_swap]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a21 : W m1 (a.toNat + 64) = A2 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA2]
  have a51 : W m1 (a.toNat + 160) = A5 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA5]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  repeat sx_step
  -- lr_cmp(a + 64, w) != 1
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, a21, z1, cmpCode_zero]
  by_cases h1 : A2 = 0
  case pos =>
    simp only [h1, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    simp only [op_rebalance_swap]
    fm_close
  simp only [h1, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  -- get(w + 1056, pool_validator, a + 160, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw] at hW2 hF2
  simp only [a51, z1] at hW2
  have hG2 := Ag.word hG1 hF2 (by omega)
  generalize hRV : S.get (4, A5, 0) = RV at hW2
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  rw [hW2] at hW3
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by fm_ag), z1]
  have a53 : W m3 (a.toNat + 160) = A5 := by rw [hG3.W (by fm_ag), a51]
  repeat sx_step
  -- get(w + 1056, pool_user, a + 160, w)
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw] at hW4 hF4
  simp only [a53, z3] at hW4
  have hG4 := Ag.word hG3 hF4 (by omega)
  have v4 : W m4 (M.wb + 32) = RV := by rw [amm_W_own hF4 (by fm_side) (by omega), hW3]
  generalize hRU : S.get (3, A5, 0) = RU at hW4
  repeat sx_step
  -- lr_copy(w + 64, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw] at hW5 hF5
  rw [hW4] at hW5
  have hG5 := Ag.word hG4 (fun x _ hx => hF5 x hx) (by omega)
  have hR5 : H.Rel m5 S := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have v5 : W m5 (M.wb + 32) = RV := by rw [amm_W_far hF5 (by omega), v4]
  repeat sx_step
  -- lr_set(w + 1056, K)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw] at hW6 hF6
  replace hW6 : W m6 (M.wb + 1056) = 11596603829475833292295541813589174547147720046634007415068360942204619893 := by
    simpa using hW6
  have hG6 := Ag.word hG5 (fun x _ hx => hF6 x hx) (by omega)
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have v6 : W m6 (M.wb + 32) = RV := by rw [amm_W_far hF6 (by omega), v5]
  have u6 : W m6 (M.wb + 64) = RU := by rw [amm_W_far hF6 (by omega), hW5]
  have a26 : W m6 (a.toNat + 64) = A2 := by rw [hG6.W (by fm_ag), a21]
  repeat sx_step
  -- lr_cmp(a + 64, w + 1056) != 2
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, a26, hW6]
  by_cases h2 : A2 ≤ 11596603829475833292295541813589174547147720046634007415068360942204619893
  case neg =>
    simp only [cmpCode_ne_two, h2, ite_false]
    repeat sx_step
    refine ⟨5, _, _, rfl, rfl, ?_⟩
    simp only [op_rebalance_swap]
    fm_close
  simp only [cmpCode_ne_two, h2, ite_true]
  repeat sx_step
  -- lr_mulc(w + 1056, a + 64, 9985): fits, since amount_out is at most K
  refine (H.mulc _ S _ _ _ hR6 ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨m7, c7, rfl, hR7, hF7, hM7⟩
  g0_norm hM7
  g0_norm hF7
  rw [hw] at hF7
  rw [a26] at hM7
  rcases hM7 with ⟨-, rfl, hW7⟩ | ⟨hov, -⟩
  case inr => exfalso; simp only [Nat.reducePow] at hov; omega
  simp only [Post.bind_ok']
  rw [hw] at hW7
  have hG7 := Ag.word hG6 hF7 (by omega)
  have v7 : W m7 (M.wb + 32) = RV := by rw [amm_W_own hF7 (by fm_side) (by omega), v6]
  have u7 : W m7 (M.wb + 64) = RU := by rw [amm_W_own hF7 (by fm_side) (by omega), u6]
  repeat sx_step
  -- lr_divc(w + 1088, w + 1056, 10000)
  refine (H.divc _ S _ _ _ hR7 ?_ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · decide
  · fm_side
  rintro o τ ⟨rfl, m8, c8, rfl, hR8, hF8, hW8⟩
  g0_norm hW8
  g0_norm hF8
  rw [hw] at hW8 hF8
  rw [hW7] at hW8
  simp only [Post.bind_ok']
  have hG8 := Ag.word hG7 hF8 (by omega)
  have v8 : W m8 (M.wb + 32) = RV := by rw [amm_W_own hF8 (by fm_side) (by omega), v7]
  have u8 : W m8 (M.wb + 64) = RU := by rw [amm_W_own hF8 (by fm_side) (by omega), u7]
  repeat sx_step
  -- lr_set(w + 1120, 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
  simp only [Post.bind_ok']
  g0_norm hW9
  g0_norm hF9
  rw [hw] at hW9 hF9
  replace hW9 : W m9 (M.wb + 1120) = 1 := by simpa using hW9
  have hG9 := Ag.word hG8 (fun x _ hx => hF9 x hx) (by omega)
  have hR9 : H.Rel m9 S := H.frame _ _ _ hR8 (fun x hx => hF9 x (by simp only [Own] at hx; omega))
  have v9 : W m9 (M.wb + 32) = RV := by rw [amm_W_far hF9 (by omega), v8]
  have u9 : W m9 (M.wb + 64) = RU := by rw [amm_W_far hF9 (by omega), u8]
  have d9 : W m9 (M.wb + 1088) = A2 * 9985 / 10000 := by rw [amm_W_far hF9 (by omega), hW8]
  repeat sx_step
  -- lr_add(w + 1152, w + 1088, w + 1120): no carry
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
  simp only [Post.bind_ok']
  g0_norm hW10
  g0_norm hF10
  g0_norm_goal
  rw [hw, d9, hW9] at hW10
  rw [hw] at hF10
  rw [hw, d9, hW9]
  have hin : A2 * 9985 / 10000 + 1 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
  simp only [show ¬ 2 ^ 256 ≤ A2 * 9985 / 10000 + 1 by omega, decide_false]
  rw [Nat.mod_eq_of_lt hin] at hW10
  have hG10 := Ag.word hG9 (fun x _ hx => hF10 x hx) (by omega)
  have hR10 : H.Rel m10 S := H.frame _ _ _ hR9 (fun x hx => hF10 x (by simp only [Own] at hx; omega))
  have v10 : W m10 (M.wb + 32) = RV := by rw [amm_W_far hF10 (by omega), v9]
  have u10 : W m10 (M.wb + 64) = RU := by rw [amm_W_far hF10 (by omega), u9]
  repeat sx_step
  -- lr_copy(w + 96, w + 1152)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m11, c11, rfl, hW11, hF11⟩
  simp only [Post.bind_ok']
  g0_norm hW11
  g0_norm hF11
  rw [hw] at hW11 hF11
  rw [hW10] at hW11
  have hG11 := Ag.word hG10 (fun x _ hx => hF11 x hx) (by omega)
  have hR11 : H.Rel m11 S := H.frame _ _ _ hR10 (fun x hx => hF11 x (by simp only [Own] at hx; omega))
  have v11 : W m11 (M.wb + 32) = RV := by rw [amm_W_far hF11 (by omega), v10]
  have u11 : W m11 (M.wb + 64) = RU := by rw [amm_W_far hF11 (by omega), u10]
  generalize hAIN : A2 * 9985 / 10000 + 1 = AIN at hW11
  repeat sx_step
  have hmul : A2 * 9985 < 2 ^ 256 := by simp only [Nat.reducePow]; omega
  have hin' : AIN < 2 ^ 256 := by rw [← hAIN]; exact hin
  -- lr_set(w + 1056, U128_MAX)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
  simp only [Post.bind_ok']
  g0_norm hW12
  g0_norm hF12
  rw [hw] at hW12 hF12
  replace hW12 : W m12 (M.wb + 1056) = 340282366920938463463374607431768211455 := by simpa using hW12
  have hG12 := Ag.word hG11 (fun x _ hx => hF12 x hx) (by omega)
  have hR12 : H.Rel m12 S := H.frame _ _ _ hR11 (fun x hx => hF12 x (by simp only [Own] at hx; omega))
  have v12 : W m12 (M.wb + 32) = RV := by rw [amm_W_far hF12 (by omega), v11]
  have u12 : W m12 (M.wb + 64) = RU := by rw [amm_W_far hF12 (by omega), u11]
  have i12 : W m12 (M.wb + 96) = AIN := by rw [amm_W_far hF12 (by omega), hW11]
  repeat sx_step
  -- lr_cmp(w + 96, w + 1056) != 2
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, i12, hW12]
  by_cases h3 : AIN ≤ 340282366920938463463374607431768211455
  case neg =>
    simp only [cmpCode_ne_two, h3, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    simp only [Nat.reducePow] at hmul hin'
    simp only [op_rebalance_swap]
    fm_close
  simp only [cmpCode_ne_two, h3, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, U128_MAX)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m13, c13, rfl, hW13, hF13⟩
  simp only [Post.bind_ok']
  g0_norm hW13
  g0_norm hF13
  rw [hw] at hW13 hF13
  replace hW13 : W m13 (M.wb + 1056) = 340282366920938463463374607431768211455 := by simpa using hW13
  have hG13 := Ag.word hG12 (fun x _ hx => hF13 x hx) (by omega)
  have hR13 : H.Rel m13 S := H.frame _ _ _ hR12 (fun x hx => hF13 x (by simp only [Own] at hx; omega))
  have v13 : W m13 (M.wb + 32) = RV := by rw [amm_W_far hF13 (by omega), v12]
  have u13 : W m13 (M.wb + 64) = RU := by rw [amm_W_far hF13 (by omega), u12]
  have i13 : W m13 (M.wb + 96) = AIN := by rw [amm_W_far hF13 (by omega), i12]
  have a213 : W m13 (a.toNat + 64) = A2 := by rw [hG13.W (by fm_ag), a21]
  repeat sx_step
  -- lr_cmp(a + 64, w + 1056) != 2
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, a213, hW13]
  by_cases h4 : A2 ≤ 340282366920938463463374607431768211455
  case neg =>
    simp only [cmpCode_ne_two, h4, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    simp only [Nat.reducePow] at hmul hin'
    simp only [op_rebalance_swap]
    fm_close
  simp only [cmpCode_ne_two, h4, ite_true]
  repeat sx_step
  have hRVlt : RV < 2 ^ 256 := v13 ▸ W_lt m13 _
  -- lr_add(w + 1056, w + 32, w + 96): the carry is the ledger's overflow
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m14, c14, rfl, hW14, hF14⟩
  simp only [Post.bind_ok']
  g0_norm hW14
  g0_norm hF14
  g0_norm_goal
  rw [hw, v13, i13] at hW14
  rw [hw] at hF14
  rw [hw, v13, i13]
  by_cases h5 : RV + AIN < 2 ^ 256
  case neg =>
    simp only [show 2 ^ 256 ≤ RV + AIN by omega, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    refine ⟨LR_FAULT, _, _, rfl, rfl, ?_⟩
    simp only [Nat.reducePow] at hmul hin' h5
    simp only [op_rebalance_swap]
    fm_close
  simp only [show ¬ 2 ^ 256 ≤ RV + AIN by omega, decide_false]
  rw [Nat.mod_eq_of_lt h5] at hW14
  have hG14 := Ag.word hG13 (fun x _ hx => hF14 x hx) (by omega)
  have hR14 : H.Rel m14 S := H.frame _ _ _ hR13 (fun x hx => hF14 x (by simp only [Own] at hx; omega))
  have v14 : W m14 (M.wb + 32) = RV := by rw [amm_W_far hF14 (by omega), v13]
  have u14 : W m14 (M.wb + 64) = RU := by rw [amm_W_far hF14 (by omega), u13]
  have i14 : W m14 (M.wb + 96) = AIN := by rw [amm_W_far hF14 (by omega), i13]
  repeat sx_step
  -- lr_set(w + 1088, U128_MAX)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m15, c15, rfl, hW15, hF15⟩
  simp only [Post.bind_ok']
  g0_norm hW15
  g0_norm hF15
  rw [hw] at hW15 hF15
  replace hW15 : W m15 (M.wb + 1088) = 340282366920938463463374607431768211455 := by simpa using hW15
  have hG15 := Ag.word hG14 (fun x _ hx => hF15 x hx) (by omega)
  have hR15 : H.Rel m15 S := H.frame _ _ _ hR14 (fun x hx => hF15 x (by simp only [Own] at hx; omega))
  have v15 : W m15 (M.wb + 32) = RV := by rw [amm_W_far hF15 (by omega), v14]
  have u15 : W m15 (M.wb + 64) = RU := by rw [amm_W_far hF15 (by omega), u14]
  have i15 : W m15 (M.wb + 96) = AIN := by rw [amm_W_far hF15 (by omega), i14]
  have s15 : W m15 (M.wb + 1056) = RV + AIN := by rw [amm_W_far hF15 (by omega), hW14]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) != 2
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, s15, hW15]
  by_cases h6 : RV + AIN ≤ 340282366920938463463374607431768211455
  case neg =>
    simp only [cmpCode_ne_two, h6, ite_false]
    repeat sx_step
    refine ⟨6, _, _, rfl, rfl, ?_⟩
    simp only [Nat.reducePow] at hmul hin' h5
    simp only [op_rebalance_swap]
    fm_close
  simp only [cmpCode_ne_two, h6, ite_true]
  repeat sx_step
  have hrun := amm_rs_run (argv σ.mem a.toNat) arrs S A2 A5 RV RU AIN (by simp only [argv]; exact hA2) (by simp only [argv]; exact hA5) hRV hRU hAIN h1 h2 h3 h4 h6
  clear hAIN hmul hin hin' h1 h2 h3 h4 h6 hW2 hW3 hW4 hW5 hW6 hW7 hW8 d9 hW9 hW10 hW11 hW12 hW13 hW14 hW15 s15
  have a215 : W m15 (a.toNat + 64) = A2 := by rw [hG15.W (by fm_ag), a21]
  -- lr_cmp(w + 64, a + 64) != 0
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, u15, a215]
  by_cases h7 : A2 ≤ RU
  case neg =>
    simp only [cmpCode_ne_zero, h7, ite_false]
    repeat sx_step
    refine ⟨4, _, _, rfl, rfl, ?_⟩
    rw [hrun]
    simp only [h7, ite_true, ite_false, Matches]
    exact ⟨rfl, hR15⟩
  simp only [cmpCode_ne_zero, h7, ite_true]
  repeat sx_step
  -- lr_add(w + 1056, w + 32, w + 96): no carry
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m16, c16, rfl, hW16, hF16⟩
  simp only [Post.bind_ok']
  g0_norm hW16
  g0_norm hF16
  g0_norm_goal
  rw [hw, v15, i15] at hW16
  rw [hw] at hF16
  rw [hw, v15, i15]
  simp only [Nat.not_le.mpr h5, decide_false]
  rw [Nat.mod_eq_of_lt h5] at hW16
  have hG16 := Ag.word hG15 (fun x _ hx => hF16 x hx) (by omega)
  have hR16 : H.Rel m16 S := H.frame _ _ _ hR15 (fun x hx => hF16 x (by simp only [Own] at hx; omega))
  have v16 : W m16 (M.wb + 32) = RV := by rw [amm_W_far hF16 (by omega), v15]
  have u16 : W m16 (M.wb + 64) = RU := by rw [amm_W_far hF16 (by omega), u15]
  have i16 : W m16 (M.wb + 96) = AIN := by rw [amm_W_far hF16 (by omega), i15]
  have z16 : W m16 M.wb = 0 := by rw [hG16.W (by fm_ag), z1]
  have a516 : W m16 (a.toNat + 160) = A5 := by rw [hG16.W (by fm_ag), a51]
  repeat sx_step
  -- get(w + 1088, reserved, a + 160, w)
  refine (H.get _ S _ _ _ _ hR16 ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m17, c17, rfl, hR17, hW17, hF17⟩
  g0_norm hW17
  g0_norm hF17
  simp only [Post.bind_ok']
  rw [hw] at hW17 hF17
  simp only [a516, z16] at hW17
  have hG17 := Ag.word hG16 hF17 (by omega)
  have v17 : W m17 (M.wb + 32) = RV := by rw [amm_W_own hF17 (by fm_side) (by omega), v16]
  have u17 : W m17 (M.wb + 64) = RU := by rw [amm_W_own hF17 (by fm_side) (by omega), u16]
  have i17 : W m17 (M.wb + 96) = AIN := by rw [amm_W_own hF17 (by fm_side) (by omega), i16]
  have s17 : W m17 (M.wb + 1056) = RV + AIN := by rw [amm_W_own hF17 (by fm_side) (by omega), hW16]
  repeat sx_step
  -- lr_cmp(w + 1056, w + 1088) != 0
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, s17, hW17]
  by_cases h8 : S.get (17, A5, 0) ≤ RV + AIN
  case neg =>
    simp only [cmpCode_ne_zero, h8, ite_false]
    repeat sx_step
    refine ⟨7, _, _, rfl, rfl, ?_⟩
    rw [hrun]
    simp only [h7, h8, ite_true, ite_false, Matches]
    exact ⟨rfl, hR17⟩
  simp only [cmpCode_ne_zero, h8, ite_true]
  repeat sx_step
  -- lr_add(w + 1056, w + 32, w + 96): no carry
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m18, c18, rfl, hW18, hF18⟩
  simp only [Post.bind_ok']
  g0_norm hW18
  g0_norm hF18
  g0_norm_goal
  rw [hw, v17, i17] at hW18
  rw [hw] at hF18
  rw [hw, v17, i17]
  simp only [Nat.not_le.mpr h5, decide_false]
  rw [Nat.mod_eq_of_lt h5] at hW18
  have hG18 := Ag.word hG17 (fun x _ hx => hF18 x hx) (by omega)
  have hR18 : H.Rel m18 S := H.frame _ _ _ hR17 (fun x hx => hF18 x (by simp only [Own] at hx; omega))
  have u18 : W m18 (M.wb + 64) = RU := by rw [amm_W_far hF18 (by omega), u17]
  have i18 : W m18 (M.wb + 96) = AIN := by rw [amm_W_far hF18 (by omega), i17]
  have z18 : W m18 M.wb = 0 := by rw [hG18.W (by fm_ag), z1]
  have a518 : W m18 (a.toNat + 160) = A5 := by rw [hG18.W (by fm_ag), a51]
  repeat sx_step
  -- put(pool_validator, a + 160, w, w + 1056)
  refine (H.put _ S _ _ _ _ hR18 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m19, c19, rfl, hR19, hF19⟩
  simp only [Post.bind_ok']
  g0_norm hR19
  rw [hw, z18, a518, hW18] at hR19
  have hG19 := Ag.keep hG18 hF19
  have u19 : W m19 (M.wb + 64) = RU := by rw [amm_W_keep hF19 (by fm_side), u18]
  have i19 : W m19 (M.wb + 96) = AIN := by rw [amm_W_keep hF19 (by fm_side), i18]
  have a219 : W m19 (a.toNat + 64) = A2 := by rw [hG19.W (by fm_ag), a21]
  repeat sx_step
  have hRUlt : RU < 2 ^ 256 := u19 ▸ W_lt m19 _
  -- lr_sub(w + 1056, w + 64, a + 64): no borrow
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · fm_side
  · fm_side
  · fm_side
  · fm_side
  rintro o τ ⟨rfl, m20, c20, rfl, hW20, hF20⟩
  simp only [Post.bind_ok']
  g0_norm hW20
  g0_norm hF20
  g0_norm_goal
  rw [hw, u19, a219] at hW20
  rw [hw] at hF20
  rw [hw, u19, a219]
  rw [sub_mod_of_le hRUlt h7] at hW20
  generalize hRD : RU - A2 = RD at hW20
  replace hRD : amm_Opaque (RU - A2 = RD) := hRD
  simp only [Nat.not_lt.mpr h7, decide_false]
  have hG20 := Ag.word hG19 (fun x _ hx => hF20 x hx) (by omega)
  have hR20 := H.frame _ _ _ hR19 (fun x hx => hF20 x (by simp only [Own] at hx; omega))
  have i20 : W m20 (M.wb + 96) = AIN := by rw [amm_W_far hF20 (by omega), i19]
  have z20 : W m20 M.wb = 0 := by rw [hG20.W (by fm_ag), z1]
  have a520 : W m20 (a.toNat + 160) = A5 := by rw [hG20.W (by fm_ag), a51]
  repeat sx_step
  -- put(pool_user, a + 160, w, w + 1056)
  refine (H.put _ _ _ _ _ _ hR20 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m21, c21, rfl, hR21, hF21⟩
  simp only [Post.bind_ok']
  g0_norm hR21
  rw [hw, z20, a520, hW20] at hR21
  have hG21 := Ag.keep hG20 hF21
  have i21 : W m21 (M.wb + 96) = AIN := by rw [amm_W_keep hF21 (by fm_side), i20]
  have z21 : W m21 M.wb = 0 := by rw [hG21.W (by fm_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 96)
  refine (H.put _ _ _ _ _ _ hR21 ?_).mono ?_
  · fm_side
  rintro o τ ⟨⟨r, rfl⟩, m22, c22, rfl, hR22, hF22⟩
  simp only [Post.bind_ok']
  g0_norm hR22
  rw [hw, z21, i21] at hR22
  repeat sx_step
  refine ⟨0, _, _, rfl, rfl, ?_⟩
  rw [hrun]
  simp only [h7, h8, ite_true, Matches]
  rw [show RU - A2 = RD from hRD]
  exact ⟨by trivial, hR22⟩

end Gen0.FMN

/-
  gen0's tip20_node arithmetic ops (quote_token, next_quote_token, change_policy,
  get_pending_rewards) refine their ledger ops.
-/
import Gen0.T20N.Base

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

/-! The ledger's runs of these ops, by rewriting (simp's proofs of them send the kernel into
unary arithmetic on 2^256, so every step here is a rw or a split). -/

theorem arith_bind_ok {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := Eq.trans rfl rfl
theorem arith_bind_err {ε α β : Type} (e : ε) (f : α → Except ε β) :
    (Except.error e >>= f) = Except.error e := Eq.trans rfl rfl
theorem arith_upd_same (f : Nat → Nat) (i v : Nat) : Ledger.upd f i v i = v := by simp [Ledger.upd]

/-- Run a ledger op body by rewriting, splitting each condition and dropping the impossible side. -/
syntax "arith_run" : tactic
macro_rules
  | `(tactic| arith_run) => `(tactic| repeat (first
      | rw [arith_bind_ok] | rw [arith_bind_err] | rw [arith_upd_same] | rw [Ledger.AOp.apply] | rw [Bool.false_and]
      | rw [Ledger.execB] | rw [Ledger.execS] | rw [Ledger.Ctx.eval] | rw [Ledger.evalE] | rw [Ledger.assignStep]
      | (split <;> (try contradiction) <;> (try (exfalso; omega)))))

theorem arith_u128 : Ledger.Specs.tip20_node.u128 = fun _ => false := funext u128_tip20_node

/-- The ledger's run of an op, by simp with non-rfl bind lemmas (an rfl bind lemma leaves the kernel
a defeq check that evaluates 2^256 in unary). -/
macro "arith_spec" "[" hs:Lean.Parser.Tactic.simpLemma,* "]" : tactic => `(tactic| simp only [Ledger.runOp, arith_u128, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds, Ledger.upd,
      Ledger.W256, Ledger.W128, arith_bind_ok, arith_bind_err, Nat.reducePow, decide_eq_true_eq, decide_eq_false_iff_not,
      ite_true, ite_false, reduceIte, Bool.false_and, Bool.false_eq_true, Bool.true_and, ne_eq, not_false_eq_true,
      not_true_eq_false, ge_iff_le, Nat.reduceEqDiff, Nat.reduceLeDiff, Nat.reduceSub, Nat.reduceAdd,
      Nat.reduceMul, Nat.reduceDiv, Nat.reduceLT, $hs,*])


theorem arith_quote_exec (c : Ledger.Ctx) (hX : c.store.get (2, 0, 0) < 2 ^ 256) :
    Ledger.execB (fun _ => false) op_quote_token.body c =
      .ok { c with locs := Ledger.upd c.locs 0 (c.store.get (2, 0, 0)), store := c.store.set (11, 0, 0) (c.store.get (2, 0, 0) - c.store.get (2, 0, 0) / 2 ^ 160 * 2 ^ 160), writes := c.writes + 1 } := by
  have h1 : c.store.get (2, 0, 0) / 2 ^ 160 * 2 ^ 160 < Ledger.W256 := Nat.lt_of_le_of_lt (Nat.div_mul_le_self _ _) hX
  have h2 := Nat.div_mul_le_self (c.store.get (2, 0, 0)) (2 ^ 160)
  have h3 : (2 ^ 160 : Nat) ≠ 0 := by decide
  rw [op_quote_token, show (1461501637330902918203684832716283019655932542976 : Nat) = 2 ^ 160 by rfl]
  generalize (2 ^ 160 : Nat) = K at h1 h2 h3 ⊢
  arith_run
  all_goals rfl

/-- The ledger's quote_token: the low 160 bits of the quote cell. -/
theorem arith_quote_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (hX : S.get (2, 0, 0) < 2 ^ 256) :
    Ledger.runOp Ledger.Specs.tip20_node op_quote_token args arrs S =
      (.ok, S.set (11, 0, 0) (S.get (2, 0, 0) - S.get (2, 0, 0) / 2 ^ 160 * 2 ^ 160)) := by
  rw [Ledger.runOp, arith_u128, arith_quote_exec _ hX]

set_option maxHeartbeats 400000 in
theorem quote_token_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_quote_token" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_quote_token (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.quote_token rfl (by omega)
  simp only [g0_tlg_tip20_node_quote_token]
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
  -- get(w + 1056, quote_token, w, w)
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
  generalize hX : S.get (2, 0, 0) = X at hW2
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw, hW2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  repeat sx_step
  -- lr_set(w + 1056, ADDR_MOD)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw] at hW4 hF4
  have hA4 := Ag.word hA3 (fun x _ hx => hF4 x hx) (by omega)
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  repeat sx_step
  -- lr_iszero(w + 1056)
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4]
  repeat sx_step
  have hK : W m4 (M.wb + 1056) = 2 ^ 160 := by rw [hW4]
  have hXlt : X < 2 ^ 256 := hW2 ▸ W_lt m2 _
  have hle : X / 2 ^ 160 * 2 ^ 160 ≤ X := Nat.div_mul_le_self X _
  have w32 : W m4 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF4 x (by omega), hW3]
  -- lr_div(w + 1088, w + 32, w + 1056)
  refine (H.div _ S _ _ _ hR4 ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · g0_norm_goal; rw [hw, hK]; decide
  · n0_side
  rintro o τ ⟨rfl, m5, c5, rfl, hR5, hF5, hW5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw, hK, w32] at hW5
  rw [hw] at hF5
  have hA5 := Ag.word hA4 hF5 (by omega)
  have w32' : W m5 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF5 x (by simp only [Own]; omega) (by omega), w32]
  repeat sx_step
  -- lr_set(w + 1120, ADDR_MOD)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw] at hW6 hF6
  have hA6 := Ag.word hA5 (fun x _ hx => hF6 x hx) (by omega)
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have hK6 : W m6 (M.wb + 1120) = 2 ^ 160 := by rw [hW6]
  have w1088 : W m6 (M.wb + 1088) = X / 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF6 x (by omega), hW5]
  have w32'' : W m6 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF6 x (by omega), w32']
  repeat sx_step
  -- lr_mul(w + 1152, w + 1088, w + 1120): fits
  refine (H.mul _ S _ _ _ hR6 ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨m7, c7, rfl, hR7, hF7, hM7⟩
  g0_norm hF7
  g0_norm hM7
  rw [hw, w1088, hK6] at hM7
  rw [hw] at hF7
  rcases hM7 with ⟨-, rfl, hW7⟩ | ⟨hov, -⟩
  case inr => exfalso; omega
  simp only [Post.bind_ok']
  have hA7 := Ag.word hA6 hF7 (by omega)
  have w32'3 : W m7 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF7 x (by simp only [Own]; omega) (by omega), w32'']
  repeat sx_step
  -- lr_sub(w + 1184, w + 32, w + 1152): borrows nothing
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hW8
  g0_norm hF8
  g0_norm_goal
  rw [hw, w32'3, hW7] at hW8
  rw [hw] at hF8
  rw [hw, w32'3, hW7]
  rw [sub_mod_of_le hXlt hle] at hW8
  simp only [show ¬ X < X / 2 ^ 160 * 2 ^ 160 by omega, decide_false]
  have hA8 := Ag.word hA7 (fun x _ hx => hF8 x hx) (by omega)
  have hR8 : H.Rel m8 S := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
  have z8 : W m8 M.wb = 0 := by rw [hA8.W (by n0_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1184)
  refine (H.put _ S _ _ _ _ hR8 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hF9⟩
  simp only [Post.bind_ok']
  g0_norm hR9
  rw [hw, z8, hW8] at hR9
  repeat sx_step
  refine ⟨0, m9, c9, rfl, rfl, ?_⟩
  rw [arith_quote_run _ _ _ (hX ▸ hXlt), hX]
  exact ⟨rfl, hR9⟩

theorem arith_nquote_exec (c : Ledger.Ctx) (hX : c.store.get (3, 0, 0) < 2 ^ 256) :
    Ledger.execB (fun _ => false) op_next_quote_token.body c =
      .ok { c with locs := Ledger.upd c.locs 0 (c.store.get (3, 0, 0)), store := c.store.set (11, 0, 0) (c.store.get (3, 0, 0) - c.store.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160), writes := c.writes + 1 } := by
  have h1 : c.store.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 < Ledger.W256 := Nat.lt_of_le_of_lt (Nat.div_mul_le_self _ _) hX
  have h2 := Nat.div_mul_le_self (c.store.get (3, 0, 0)) (2 ^ 160)
  have h3 : (2 ^ 160 : Nat) ≠ 0 := by decide
  rw [op_next_quote_token, show (1461501637330902918203684832716283019655932542976 : Nat) = 2 ^ 160 by rfl]
  generalize (2 ^ 160 : Nat) = K at h1 h2 h3 ⊢
  arith_run
  all_goals rfl

/-- The ledger's next_quote_token: the low 160 bits of the next quote cell. -/
theorem arith_nquote_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (hX : S.get (3, 0, 0) < 2 ^ 256) :
    Ledger.runOp Ledger.Specs.tip20_node op_next_quote_token args arrs S =
      (.ok, S.set (11, 0, 0) (S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160)) := by
  rw [Ledger.runOp, arith_u128, arith_nquote_exec _ hX]

set_option maxHeartbeats 400000 in
theorem next_quote_token_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_next_quote_token" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_next_quote_token (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call F.next_quote_token rfl (by omega)
  simp only [g0_tlg_tip20_node_next_quote_token]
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
  -- get(w + 1056, next_quote_token, w, w)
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
  generalize hX : S.get (3, 0, 0) = X at hW2
  repeat sx_step
  -- lr_copy(w + 32, w + 1056)
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw, hW2] at hW3
  rw [hw] at hF3
  have hA3 := Ag.word hA2 (fun x _ hx => hF3 x hx) (by omega)
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  repeat sx_step
  -- lr_set(w + 1056, ADDR_MOD)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw] at hW4 hF4
  have hA4 := Ag.word hA3 (fun x _ hx => hF4 x hx) (by omega)
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  repeat sx_step
  -- lr_iszero(w + 1056)
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW4]
  repeat sx_step
  have hK : W m4 (M.wb + 1056) = 2 ^ 160 := by rw [hW4]
  have hXlt : X < 2 ^ 256 := hW2 ▸ W_lt m2 _
  have hle : X / 2 ^ 160 * 2 ^ 160 ≤ X := Nat.div_mul_le_self X _
  have w32 : W m4 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF4 x (by omega), hW3]
  -- lr_div(w + 1088, w + 32, w + 1056)
  refine (H.div _ S _ _ _ hR4 ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · g0_norm_goal; rw [hw, hK]; decide
  · n0_side
  rintro o τ ⟨rfl, m5, c5, rfl, hR5, hF5, hW5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw, hK, w32] at hW5
  rw [hw] at hF5
  have hA5 := Ag.word hA4 hF5 (by omega)
  have w32' : W m5 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF5 x (by simp only [Own]; omega) (by omega), w32]
  repeat sx_step
  -- lr_set(w + 1120, ADDR_MOD)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw] at hW6 hF6
  have hA6 := Ag.word hA5 (fun x _ hx => hF6 x hx) (by omega)
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have hK6 : W m6 (M.wb + 1120) = 2 ^ 160 := by rw [hW6]
  have w1088 : W m6 (M.wb + 1088) = X / 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF6 x (by omega), hW5]
  have w32'' : W m6 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF6 x (by omega), w32']
  repeat sx_step
  -- lr_mul(w + 1152, w + 1088, w + 1120): fits
  refine (H.mul _ S _ _ _ hR6 ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨m7, c7, rfl, hR7, hF7, hM7⟩
  g0_norm hF7
  g0_norm hM7
  rw [hw, w1088, hK6] at hM7
  rw [hw] at hF7
  rcases hM7 with ⟨-, rfl, hW7⟩ | ⟨hov, -⟩
  case inr => exfalso; omega
  simp only [Post.bind_ok']
  have hA7 := Ag.word hA6 hF7 (by omega)
  have w32'3 : W m7 (M.wb + 32) = X := by rw [W_congr fun x h1 h2 => hF7 x (by simp only [Own]; omega) (by omega), w32'']
  repeat sx_step
  -- lr_sub(w + 1184, w + 32, w + 1152): borrows nothing
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hW8
  g0_norm hF8
  g0_norm_goal
  rw [hw, w32'3, hW7] at hW8
  rw [hw] at hF8
  rw [hw, w32'3, hW7]
  rw [sub_mod_of_le hXlt hle] at hW8
  simp only [show ¬ X < X / 2 ^ 160 * 2 ^ 160 by omega, decide_false]
  have hA8 := Ag.word hA7 (fun x _ hx => hF8 x hx) (by omega)
  have hR8 : H.Rel m8 S := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
  have z8 : W m8 M.wb = 0 := by rw [hA8.W (by n0_ag), z1]
  repeat sx_step
  -- put(out, w, w, w + 1184)
  refine (H.put _ S _ _ _ _ hR8 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hF9⟩
  simp only [Post.bind_ok']
  g0_norm hR9
  rw [hw, z8, hW8] at hR9
  repeat sx_step
  refine ⟨0, m9, c9, rfl, rfl, ?_⟩
  rw [arith_nquote_run _ _ _ (hX ▸ hXlt), hX]
  exact ⟨rfl, hR9⟩

/-! change_policy -/

theorem arith_cp1 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h0 : S.get (0, args 0, 0) = 0) :
    Ledger.runOp Ledger.Specs.tip20_node op_change_policy args arrs S = (.stop (.revert "Unauthorized"), S) := by
  arith_spec [op_change_policy, h0]

theorem arith_cp2 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h0 : S.get (0, args 0, 0) ≠ 0)
    (h1 : 2 ≤ args 1) (h2 : S.get (16, args 1, 0) ≠ 1) :
    Ledger.runOp Ledger.Specs.tip20_node op_change_policy args arrs S = (.stop (.revert "InvalidPolicy"), S) := by
  arith_spec [op_change_policy, h0, h1, h2]

theorem arith_cp3 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h0 : S.get (0, args 0, 0) ≠ 0)
    (h1 : args 1 < 2 ∨ S.get (16, args 1, 0) = 1) (h2 : S.get (18, 0, 0) ≠ 1) :
    Ledger.runOp Ledger.Specs.tip20_node op_change_policy args arrs S = (.ok, S.set (17, 0, 0) (args 1)) := by
  by_cases hp : 2 ≤ args 1
  · have h1' : S.get (16, args 1, 0) = 1 := by omega
    arith_spec [op_change_policy, h0, hp, h1', h2]
  · arith_spec [op_change_policy, h0, hp, h2]

theorem arith_cp4 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h0 : S.get (0, args 0, 0) ≠ 0)
    (h1 : args 1 < 2 ∨ S.get (16, args 1, 0) = 1) (h2 : S.get (18, 0, 0) = 1) (hQ : S.get (3, 0, 0) < 2 ^ 256)
    (h3 : 2 ^ 256 ≤ args 1 * 2 ^ 160) :
    Ledger.runOp Ledger.Specs.tip20_node op_change_policy args arrs S = (.stop .overflow, S) := by
  have q1 : S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 < 2 ^ 256 := Nat.lt_of_le_of_lt (Nat.div_mul_le_self _ _) hQ
  have q2 := Nat.div_mul_le_self (S.get (3, 0, 0)) (2 ^ 160)
  have q3 : ¬ args 1 * 2 ^ 160 < 2 ^ 256 := by omega
  simp only [Nat.reducePow] at q1 q2 q3
  by_cases hp : 2 ≤ args 1
  · have h1' : S.get (16, args 1, 0) = 1 := by omega
    arith_spec [op_change_policy, h0, hp, h1', h2, q1, q2, q3]
  · arith_spec [op_change_policy, h0, hp, h2, q1, q2, q3]

theorem arith_cp5 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h0 : S.get (0, args 0, 0) ≠ 0)
    (h1 : args 1 < 2 ∨ S.get (16, args 1, 0) = 1) (h2 : S.get (18, 0, 0) = 1) (hQ : S.get (3, 0, 0) < 2 ^ 256)
    (h3 : args 1 * 2 ^ 160 < 2 ^ 256)
    (h4 : 2 ^ 256 ≤ S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160) :
    Ledger.runOp Ledger.Specs.tip20_node op_change_policy args arrs S = (.stop .overflow, S) := by
  have q1 : S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 < 2 ^ 256 := Nat.lt_of_le_of_lt (Nat.div_mul_le_self _ _) hQ
  have q2 := Nat.div_mul_le_self (S.get (3, 0, 0)) (2 ^ 160)
  have q3 : ¬ S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160 < 2 ^ 256 := by omega
  simp only [Nat.reducePow] at q1 q2 q3 h3
  by_cases hp : 2 ≤ args 1
  · have h1' : S.get (16, args 1, 0) = 1 := by omega
    arith_spec [op_change_policy, h0, hp, h1', h2, q1, q2, q3, h3]
  · arith_spec [op_change_policy, h0, hp, h2, q1, q2, q3, h3]

set_option maxRecDepth 100000 in
theorem arith_cp6 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h0 : S.get (0, args 0, 0) ≠ 0)
    (h1 : args 1 < 2 ∨ S.get (16, args 1, 0) = 1) (h2 : S.get (18, 0, 0) = 1) (hQ : S.get (3, 0, 0) < 2 ^ 256)
    (h4 : S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160 < 2 ^ 256)
    (h5 : S.get (3, 0, 0) / 2 ^ 224 * 2 ^ 224 ≤
      2 ^ 256 - 1 - (S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160)) :
    Ledger.runOp Ledger.Specs.tip20_node op_change_policy args arrs S =
      (.ok, S.set (3, 0, 0) (S.get (3, 0, 0) / 2 ^ 224 * 2 ^ 224 +
        (S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160))) := by
  have q1 : S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 < 2 ^ 256 := Nat.lt_of_le_of_lt (Nat.div_mul_le_self _ _) hQ
  have q2 := Nat.div_mul_le_self (S.get (3, 0, 0)) (2 ^ 160)
  have q3 : args 1 * 2 ^ 160 < 2 ^ 256 := Nat.lt_of_le_of_lt (Nat.le_add_left _ _) h4
  have q4 : S.get (3, 0, 0) / 2 ^ 224 * 2 ^ 224 < 2 ^ 256 :=
    Nat.lt_of_le_of_lt (Nat.div_mul_le_self (S.get (3, 0, 0)) (2 ^ 224)) hQ
  have q5 : S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160 ≤ 2 ^ 256 - 1 :=
    Nat.le_sub_one_of_lt h4
  have q6 : S.get (3, 0, 0) / 2 ^ 224 * 2 ^ 224 +
      (S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160) < 2 ^ 256 :=
    Nat.lt_of_le_of_lt (Nat.add_le_of_le_sub q5 h5) (Nat.sub_lt (Nat.pos_of_ne_zero (by decide)) Nat.one_pos)
  simp only [Nat.reducePow, Nat.reduceSub] at q1 q2 q3 q4 q5 q6 h4 h5 ⊢
  by_cases hp : 2 ≤ args 1
  · have h1' : S.get (16, args 1, 0) = 1 := by omega
    arith_spec [op_change_policy, h0, hp, h1', h2, q1, q2, q3, q4, q5, q6, h4, h5]
  · arith_spec [op_change_policy, h0, hp, h2, q1, q2, q3, q4, q5, q6, h4, h5]

set_option maxRecDepth 100000 in
theorem arith_cp7 (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) (h0 : S.get (0, args 0, 0) ≠ 0)
    (h1 : args 1 < 2 ∨ S.get (16, args 1, 0) = 1) (h2 : S.get (18, 0, 0) = 1) (hQ : S.get (3, 0, 0) < 2 ^ 256)
    (h4 : S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160 < 2 ^ 256)
    (h5 : ¬ S.get (3, 0, 0) / 2 ^ 224 * 2 ^ 224 ≤
      2 ^ 256 - 1 - (S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160)) :
    Ledger.runOp Ledger.Specs.tip20_node op_change_policy args arrs S = (.ok, S) := by
  have q1 : S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 < 2 ^ 256 := Nat.lt_of_le_of_lt (Nat.div_mul_le_self _ _) hQ
  have q2 := Nat.div_mul_le_self (S.get (3, 0, 0)) (2 ^ 160)
  have q3 : args 1 * 2 ^ 160 < 2 ^ 256 := Nat.lt_of_le_of_lt (Nat.le_add_left _ _) h4
  have q4 : S.get (3, 0, 0) / 2 ^ 224 * 2 ^ 224 < 2 ^ 256 :=
    Nat.lt_of_le_of_lt (Nat.div_mul_le_self (S.get (3, 0, 0)) (2 ^ 224)) hQ
  have q5 : S.get (3, 0, 0) - S.get (3, 0, 0) / 2 ^ 160 * 2 ^ 160 + args 1 * 2 ^ 160 ≤ 2 ^ 256 - 1 :=
    Nat.le_sub_one_of_lt h4
  simp only [Nat.reducePow, Nat.reduceSub] at q1 q2 q3 q4 q5 h4 h5
  by_cases hp : 2 ≤ args 1
  · have h1' : S.get (16, args 1, 0) = 1 := by omega
    arith_spec [op_change_policy, h0, hp, h1', h2, q1, q2, q3, q4, q5, h4, h5]
  · arith_spec [op_change_policy, h0, hp, h2, q1, q2, q3, q4, q5, h4, h5]

theorem arith_cmp_eq (x y : Nat) : cmpCode x y = 1#64 ↔ x = y := by
  unfold cmpCode
  by_cases h1 : x < y <;> by_cases h2 : x = y <;> simp [h1, h2] <;> omega

set_option maxHeartbeats 1000000 in
set_option maxRecDepth 100000 in
theorem change_policy_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_change_policy" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_change_policy (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  have A1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp [argv]
  generalize hS0 : W σ.mem a.toNat = S0 at A0
  generalize hP : W σ.mem (a.toNat + 32) = P at A1
  generalize hargs : argv σ.mem a.toNat = args at A0 A1 ⊢
  apply sx_call F.change_policy rfl (by omega)
  simp only [g0_tlg_tip20_node_change_policy]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = S0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hS0]
  have a11 : W m1 (a.toNat + 32) = P := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hP]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  have k6 : W m1 (M.wb + 736) = 0 := by
    have := hC1 6 (by omega); simp only [Nat.add_assoc, Nat.reduceMul, Nat.reduceAdd] at this; rw [this]; rfl
  repeat sx_step
  -- get(w + 1056, roles, a, w + 736): the sender's admin bit
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, k6] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have p2 : W m2 (a.toNat + 32) = P := by rw [hG2.W (by n0_ag), a11]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, z2, cmpCode_zero]
  by_cases h0 : S.get (0, S0, 0) = 0
  case pos =>
    simp only [h0, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine ⟨3, m2, c2, rfl, rfl, ?_⟩
    rw [arith_cp1 _ _ _ (by rw [A0]; exact h0)]
    exact ⟨rfl, hR2⟩
  simp only [h0, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m3, c3, rfl, hW3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hW3
  g0_norm hF3
  rw [hw] at hW3 hF3
  replace hW3 : W m3 (M.wb + 1056) = 2 := by rw [hW3]
  have hR3 : H.Rel m3 S := H.frame _ _ _ hR2 (fun x hx => hF3 x (by simp only [Own] at hx; omega))
  have hG3 := Ag.word hG2 (fun x _ hx => hF3 x hx) (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by n0_ag), z1]
  have p3 : W m3 (a.toNat + 32) = P := by rw [hG3.W (by n0_ag), a11]
  try clear hF3
  try clear z2
  try clear p2
  try clear hR2
  try clear hG2
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, p3, hW3]
  by_cases hp : 2 ≤ P
  case neg =>
    simp only [cmpCode_ne_zero, hp, ite_false]
    repeat sx_step
    have hpol : P < 2 ∨ S.get (16, P, 0) = 1 := Or.inl (by omega)
    refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
    g0_norm hW4
    g0_norm hF4
    simp only [Post.bind_ok']
    rw [hw, z3] at hW4
    rw [hw] at hF4
    have hG4 := Ag.word hG3 hF4 (by omega)
    have z4 : W m4 M.wb = 0 := by rw [hG4.W (by n0_ag), z1]
    have p4 : W m4 (a.toNat + 32) = P := by rw [hG4.W (by n0_ag), a11]
    try clear hW3
    try clear hF4
    try clear z3
    try clear p3
    try clear hR3
    try clear hG3
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
    simp only [Post.bind_ok']
    g0_norm hW5
    g0_norm hF5
    rw [hw] at hW5 hF5
    replace hW5 : W m5 (M.wb + 1088) = 1 := by rw [hW5]
    have hR5 : H.Rel m5 S := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
    have hG5 := Ag.word hG4 (fun x _ hx => hF5 x hx) (by omega)
    have t5_1056 : W m5 (M.wb + 1056) = S.get (18, 0, 0) := by rw [W_congr fun x h1 h2 => hF5 x (by omega), hW4]
    have z5 : W m5 M.wb = 0 := by rw [hG5.W (by n0_ag), z1]
    have p5 : W m5 (a.toNat + 32) = P := by rw [hG5.W (by n0_ag), a11]
    try clear hW4
    try clear hF5
    try clear z4
    try clear p4
    try clear hR4
    try clear hG4
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, t5_1056, hW5]
    by_cases h18 : S.get (18, 0, 0) = 1
    case neg =>
      simp only [arith_cmp_eq, h18, ite_false, reduceCtorEq]
      repeat sx_step
      refine (H.put _ S _ _ _ _ hR5 ?_).mono ?_
      · n0_side
      rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hF6⟩
      simp only [Post.bind_ok']
      g0_norm hR6
      rw [hw, z5, p5] at hR6
      repeat sx_step
      refine ⟨0, m6, c6, rfl, rfl, ?_⟩
      rw [arith_cp3 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18, A1]
      exact ⟨rfl, hR6⟩
    simp only [arith_cmp_eq, h18, ite_true]
    repeat sx_step
    refine (H.get _ S _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
    g0_norm hW6
    g0_norm hF6
    simp only [Post.bind_ok']
    rw [hw, z5] at hW6
    rw [hw] at hF6
    have hG6 := Ag.word hG5 hF6 (by omega)
    have t6_1088 : W m6 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF6 x (by simp only [Own]; omega) (by omega), hW5]
    have z6 : W m6 M.wb = 0 := by rw [hG6.W (by n0_ag), z1]
    have p6 : W m6 (a.toNat + 32) = P := by rw [hG6.W (by n0_ag), a11]
    try clear t5_1056
    try clear hW5
    try clear hF6
    try clear z5
    try clear p5
    try clear hR5
    try clear hG5
    repeat sx_step
    have hQ : S.get (3, 0, 0) < 2 ^ 256 := hW6 ▸ W_lt _ _
    generalize hQg : S.get (3, 0, 0) = Q at hW6 hQ
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
    simp only [Post.bind_ok']
    g0_norm hW7
    g0_norm hF7
    rw [hw, hW6] at hW7
    rw [hw] at hF7
    have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
    have hG7 := Ag.word hG6 (fun x _ hx => hF7 x hx) (by omega)
    have t7_1056 : W m7 (M.wb + 1056) = Q := by rw [W_congr fun x h1 h2 => hF7 x (by omega), hW6]
    have t7_1088 : W m7 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF7 x (by omega), t6_1088]
    have z7 : W m7 M.wb = 0 := by rw [hG7.W (by n0_ag), z1]
    have p7 : W m7 (a.toNat + 32) = P := by rw [hG7.W (by n0_ag), a11]
    try clear hW6
    try clear t6_1088
    try clear hF7
    try clear z6
    try clear p6
    try clear hR6
    try clear hG6
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
    simp only [Post.bind_ok']
    g0_norm hW8
    g0_norm hF8
    rw [hw] at hW8 hF8
    replace hW8 : W m8 (M.wb + 1056) = 2 ^ 160 := by rw [hW8]
    have hR8 : H.Rel m8 S := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
    have hG8 := Ag.word hG7 (fun x _ hx => hF8 x hx) (by omega)
    have t8_32 : W m8 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF8 x (by omega), hW7]
    have t8_1088 : W m8 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF8 x (by omega), t7_1088]
    have z8 : W m8 M.wb = 0 := by rw [hG8.W (by n0_ag), z1]
    have p8 : W m8 (a.toNat + 32) = P := by rw [hG8.W (by n0_ag), a11]
    try clear hW7
    try clear t7_1056
    try clear t7_1088
    try clear hF8
    try clear z7
    try clear p7
    try clear hR7
    try clear hG7
    repeat sx_step
    refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW8]
    repeat sx_step
    refine (H.div _ S _ _ _ hR8 ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    · g0_norm_goal; rw [hw, hW8]; decide
    · n0_side
    rintro o τ ⟨rfl, m9, c9, rfl, hR9, hF9, hW9⟩
    simp only [Post.bind_ok']
    g0_norm hW9
    g0_norm hF9
    rw [hw, t8_32, hW8] at hW9
    rw [hw] at hF9
    have hG9 := Ag.word hG8 hF9 (by omega)
    have t9_32 : W m9 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF9 x (by simp only [Own]; omega) (by omega), t8_32]
    have t9_1056 : W m9 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF9 x (by simp only [Own]; omega) (by omega), hW8]
    have z9 : W m9 M.wb = 0 := by rw [hG9.W (by n0_ag), z1]
    have p9 : W m9 (a.toNat + 32) = P := by rw [hG9.W (by n0_ag), a11]
    try clear t8_32
    try clear hW8
    try clear t8_1088
    try clear hF9
    try clear z8
    try clear p8
    try clear hR8
    try clear hG8
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
    simp only [Post.bind_ok']
    g0_norm hW10
    g0_norm hF10
    rw [hw] at hW10 hF10
    replace hW10 : W m10 (M.wb + 1120) = 2 ^ 160 := by rw [hW10]
    have hR10 : H.Rel m10 S := H.frame _ _ _ hR9 (fun x hx => hF10 x (by simp only [Own] at hx; omega))
    have hG10 := Ag.word hG9 (fun x _ hx => hF10 x hx) (by omega)
    have t10_32 : W m10 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF10 x (by omega), t9_32]
    have t10_1056 : W m10 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF10 x (by omega), t9_1056]
    have t10_1088 : W m10 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF10 x (by omega), hW9]
    have z10 : W m10 M.wb = 0 := by rw [hG10.W (by n0_ag), z1]
    have p10 : W m10 (a.toNat + 32) = P := by rw [hG10.W (by n0_ag), a11]
    try clear t9_32
    try clear t9_1056
    try clear hW9
    try clear hF10
    try clear z9
    try clear p9
    try clear hR9
    try clear hG9
    repeat sx_step
    refine (H.mul _ S _ _ _ hR10 ?_ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨m11, c11, rfl, hR11, hF11, hM11⟩
    g0_norm hF11
    g0_norm hM11
    rw [hw, t10_1088, hW10] at hM11
    rw [hw] at hF11
    rcases hM11 with ⟨hml11, rfl, hW11⟩ | ⟨hov11, rfl⟩
    case inr =>
      exfalso
      have := Nat.div_mul_le_self Q (2 ^ 160)
      omega
    simp only [Post.bind_ok']
    have hG11 := Ag.word hG10 hF11 (by omega)
    have t11_32 : W m11 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), t10_32]
    have t11_1056 : W m11 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), t10_1056]
    have t11_1088 : W m11 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), t10_1088]
    have t11_1120 : W m11 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), hW10]
    have z11 : W m11 M.wb = 0 := by rw [hG11.W (by n0_ag), z1]
    have p11 : W m11 (a.toNat + 32) = P := by rw [hG11.W (by n0_ag), a11]
    try clear t10_32
    try clear t10_1056
    try clear t10_1088
    try clear hW10
    try clear hF11
    try clear z10
    try clear p10
    try clear hR10
    try clear hG10
    repeat sx_step
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
    simp only [Post.bind_ok']
    g0_norm hW12
    g0_norm hF12
    g0_norm_goal
    rw [hw, t11_32, hW11] at hW12
    rw [hw] at hF12
    rw [hw, t11_32, hW11]
    have hc12 : ¬ (Q) < (((Q) / (2 ^ 160)) * (2 ^ 160)) := by exact Nat.not_lt_of_le (Nat.div_mul_le_self Q _)
    simp only [hc12, decide_false]
    rw [sub_mod_of_le (hQ) (Nat.div_mul_le_self Q (2 ^ 160))] at hW12
    have hR12 : H.Rel m12 S := H.frame _ _ _ hR11 (fun x hx => hF12 x (by simp only [Own] at hx; omega))
    have hG12 := Ag.word hG11 (fun x _ hx => hF12 x hx) (by omega)
    have t12_32 : W m12 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_32]
    have t12_1056 : W m12 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_1056]
    have t12_1088 : W m12 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_1088]
    have t12_1120 : W m12 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_1120]
    have t12_1152 : W m12 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF12 x (by omega), hW11]
    have z12 : W m12 M.wb = 0 := by rw [hG12.W (by n0_ag), z1]
    have p12 : W m12 (a.toNat + 32) = P := by rw [hG12.W (by n0_ag), a11]
    try clear t11_32
    try clear t11_1056
    try clear t11_1088
    try clear t11_1120
    try clear hW11
    try clear hF12
    try clear z11
    try clear p11
    try clear hR11
    try clear hG11
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m13, c13, rfl, hW13, hF13⟩
    simp only [Post.bind_ok']
    g0_norm hW13
    g0_norm hF13
    rw [hw] at hW13 hF13
    replace hW13 : W m13 (M.wb + 1216) = 2 ^ 160 := by rw [hW13]
    have hR13 : H.Rel m13 S := H.frame _ _ _ hR12 (fun x hx => hF13 x (by simp only [Own] at hx; omega))
    have hG13 := Ag.word hG12 (fun x _ hx => hF13 x hx) (by omega)
    have t13_32 : W m13 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_32]
    have t13_1056 : W m13 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_1056]
    have t13_1088 : W m13 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_1088]
    have t13_1120 : W m13 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_1120]
    have t13_1152 : W m13 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_1152]
    have t13_1184 : W m13 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF13 x (by omega), hW12]
    have z13 : W m13 M.wb = 0 := by rw [hG13.W (by n0_ag), z1]
    have p13 : W m13 (a.toNat + 32) = P := by rw [hG13.W (by n0_ag), a11]
    try clear t12_32
    try clear t12_1056
    try clear t12_1088
    try clear t12_1120
    try clear t12_1152
    try clear hW12
    try clear hF13
    try clear z12
    try clear p12
    try clear hR12
    try clear hG12
    repeat sx_step
    refine (H.mul _ S _ _ _ hR13 ?_ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨m14, c14, rfl, hR14, hF14, hM14⟩
    g0_norm hF14
    g0_norm hM14
    rw [hw, p13, hW13] at hM14
    rw [hw] at hF14
    rcases hM14 with ⟨hml14, rfl, hW14⟩ | ⟨hov14, rfl⟩
    case inr =>
      simp only [Post.bind_ok']
      repeat sx_step
      refine ⟨_, m14, c14, rfl, rfl, ?_⟩
      rw [arith_cp4 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1]; exact hov14)]
      rfl
    simp only [Post.bind_ok']
    have hG14 := Ag.word hG13 hF14 (by omega)
    have t14_32 : W m14 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF14 x (by simp only [Own]; omega) (by omega), t13_32]
    have t14_1056 : W m14 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF14 x (by simp only [Own]; omega) (by omega), t13_1056]
    have t14_1088 : W m14 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF14 x (by simp only [Own]; omega) (by omega), t13_1088]
    have t14_1120 : W m14 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF14 x (by simp only [Own]; omega) (by omega), t13_1120]
    have t14_1152 : W m14 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF14 x (by simp only [Own]; omega) (by omega), t13_1152]
    have t14_1184 : W m14 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF14 x (by simp only [Own]; omega) (by omega), t13_1184]
    have t14_1216 : W m14 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF14 x (by simp only [Own]; omega) (by omega), hW13]
    have z14 : W m14 M.wb = 0 := by rw [hG14.W (by n0_ag), z1]
    have p14 : W m14 (a.toNat + 32) = P := by rw [hG14.W (by n0_ag), a11]
    try clear t13_32
    try clear t13_1056
    try clear t13_1088
    try clear t13_1120
    try clear t13_1152
    try clear t13_1184
    try clear hW13
    try clear hF14
    try clear z13
    try clear p13
    try clear hR13
    try clear hG13
    repeat sx_step
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m15, c15, rfl, hW15, hF15⟩
    simp only [Post.bind_ok']
    g0_norm hW15
    g0_norm hF15
    g0_norm_goal
    rw [hw, t14_1184, hW14] at hW15
    rw [hw] at hF15
    rw [hw, t14_1184, hW14]
    by_cases hc15 : 2 ^ 256 ≤ ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))
    case pos =>
      simp only [hc15, decide_true, bool_ne_zero, ite_true]
      repeat sx_step
      refine ⟨_, m15, c15, rfl, rfl, ?_⟩
      rw [arith_cp5 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1]; exact hml14)
        (by rw [A1, hQg]; exact hc15)]
      rfl
    simp only [hc15, decide_false]
    rw [Nat.mod_eq_of_lt (Nat.lt_of_not_le hc15)] at hW15
    have hR15 : H.Rel m15 S := H.frame _ _ _ hR14 (fun x hx => hF15 x (by simp only [Own] at hx; omega))
    have hG15 := Ag.word hG14 (fun x _ hx => hF15 x hx) (by omega)
    have t15_32 : W m15 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_32]
    have t15_1056 : W m15 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1056]
    have t15_1088 : W m15 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1088]
    have t15_1120 : W m15 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1120]
    have t15_1152 : W m15 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1152]
    have t15_1184 : W m15 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1184]
    have t15_1216 : W m15 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1216]
    have t15_1248 : W m15 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF15 x (by omega), hW14]
    have z15 : W m15 M.wb = 0 := by rw [hG15.W (by n0_ag), z1]
    have p15 : W m15 (a.toNat + 32) = P := by rw [hG15.W (by n0_ag), a11]
    try clear t14_32
    try clear t14_1056
    try clear t14_1088
    try clear t14_1120
    try clear t14_1152
    try clear t14_1184
    try clear t14_1216
    try clear hW14
    try clear hF15
    try clear z14
    try clear p14
    try clear hR14
    try clear hG14
    repeat sx_step
    have hL : ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) < 2 ^ 256 := Nat.lt_of_not_le hc15
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m16, c16, rfl, hW16, hF16⟩
    simp only [Post.bind_ok']
    g0_norm hW16
    g0_norm hF16
    rw [hw, hW15] at hW16
    rw [hw] at hF16
    have hR16 : H.Rel m16 S := H.frame _ _ _ hR15 (fun x hx => hF16 x (by simp only [Own] at hx; omega))
    have hG16 := Ag.word hG15 (fun x _ hx => hF16 x hx) (by omega)
    have t16_32 : W m16 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_32]
    have t16_1056 : W m16 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1056]
    have t16_1088 : W m16 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1088]
    have t16_1120 : W m16 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1120]
    have t16_1152 : W m16 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1152]
    have t16_1184 : W m16 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1184]
    have t16_1216 : W m16 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1216]
    have t16_1248 : W m16 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1248]
    have t16_1280 : W m16 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF16 x (by omega), hW15]
    have z16 : W m16 M.wb = 0 := by rw [hG16.W (by n0_ag), z1]
    have p16 : W m16 (a.toNat + 32) = P := by rw [hG16.W (by n0_ag), a11]
    try clear t15_32
    try clear t15_1056
    try clear t15_1088
    try clear t15_1120
    try clear t15_1152
    try clear t15_1184
    try clear t15_1216
    try clear t15_1248
    try clear hW15
    try clear hF16
    try clear z15
    try clear p15
    try clear hR15
    try clear hG15
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m17, c17, rfl, hW17, hF17⟩
    simp only [Post.bind_ok']
    g0_norm hW17
    g0_norm hF17
    rw [hw] at hW17 hF17
    replace hW17 : W m17 (M.wb + 1056) = 2 ^ 224 := by rw [hW17]
    have hR17 : H.Rel m17 S := H.frame _ _ _ hR16 (fun x hx => hF17 x (by simp only [Own] at hx; omega))
    have hG17 := Ag.word hG16 (fun x _ hx => hF17 x hx) (by omega)
    have t17_32 : W m17 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_32]
    have t17_64 : W m17 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), hW16]
    have t17_1088 : W m17 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1088]
    have t17_1120 : W m17 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1120]
    have t17_1152 : W m17 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1152]
    have t17_1184 : W m17 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1184]
    have t17_1216 : W m17 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1216]
    have t17_1248 : W m17 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1248]
    have t17_1280 : W m17 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1280]
    have z17 : W m17 M.wb = 0 := by rw [hG17.W (by n0_ag), z1]
    have p17 : W m17 (a.toNat + 32) = P := by rw [hG17.W (by n0_ag), a11]
    try clear t16_32
    try clear hW16
    try clear t16_1056
    try clear t16_1088
    try clear t16_1120
    try clear t16_1152
    try clear t16_1184
    try clear t16_1216
    try clear t16_1248
    try clear t16_1280
    try clear hF17
    try clear z16
    try clear p16
    try clear hR16
    try clear hG16
    repeat sx_step
    refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, hW17]
    repeat sx_step
    refine (H.div _ S _ _ _ hR17 ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    · g0_norm_goal; rw [hw, hW17]; decide
    · n0_side
    rintro o τ ⟨rfl, m18, c18, rfl, hR18, hF18, hW18⟩
    simp only [Post.bind_ok']
    g0_norm hW18
    g0_norm hF18
    rw [hw, t17_32, hW17] at hW18
    rw [hw] at hF18
    have hG18 := Ag.word hG17 hF18 (by omega)
    have t18_32 : W m18 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_32]
    have t18_64 : W m18 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_64]
    have t18_1056 : W m18 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), hW17]
    have t18_1120 : W m18 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_1120]
    have t18_1152 : W m18 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_1152]
    have t18_1184 : W m18 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_1184]
    have t18_1216 : W m18 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_1216]
    have t18_1248 : W m18 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_1248]
    have t18_1280 : W m18 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_1280]
    have z18 : W m18 M.wb = 0 := by rw [hG18.W (by n0_ag), z1]
    have p18 : W m18 (a.toNat + 32) = P := by rw [hG18.W (by n0_ag), a11]
    try clear t17_32
    try clear t17_64
    try clear hW17
    try clear t17_1088
    try clear t17_1120
    try clear t17_1152
    try clear t17_1184
    try clear t17_1216
    try clear t17_1248
    try clear t17_1280
    try clear hF18
    try clear z17
    try clear p17
    try clear hR17
    try clear hG17
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m19, c19, rfl, hW19, hF19⟩
    simp only [Post.bind_ok']
    g0_norm hW19
    g0_norm hF19
    rw [hw] at hW19 hF19
    replace hW19 : W m19 (M.wb + 1120) = 2 ^ 224 := by rw [hW19]
    have hR19 : H.Rel m19 S := H.frame _ _ _ hR18 (fun x hx => hF19 x (by simp only [Own] at hx; omega))
    have hG19 := Ag.word hG18 (fun x _ hx => hF19 x hx) (by omega)
    have t19_32 : W m19 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_32]
    have t19_64 : W m19 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_64]
    have t19_1056 : W m19 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1056]
    have t19_1088 : W m19 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), hW18]
    have t19_1152 : W m19 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1152]
    have t19_1184 : W m19 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1184]
    have t19_1216 : W m19 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1216]
    have t19_1248 : W m19 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1248]
    have t19_1280 : W m19 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1280]
    have z19 : W m19 M.wb = 0 := by rw [hG19.W (by n0_ag), z1]
    have p19 : W m19 (a.toNat + 32) = P := by rw [hG19.W (by n0_ag), a11]
    try clear t18_32
    try clear t18_64
    try clear t18_1056
    try clear hW18
    try clear t18_1120
    try clear t18_1152
    try clear t18_1184
    try clear t18_1216
    try clear t18_1248
    try clear t18_1280
    try clear hF19
    try clear z18
    try clear p18
    try clear hR18
    try clear hG18
    repeat sx_step
    refine (H.mul _ S _ _ _ hR19 ?_ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨m20, c20, rfl, hR20, hF20, hM20⟩
    g0_norm hF20
    g0_norm hM20
    rw [hw, t19_1088, hW19] at hM20
    rw [hw] at hF20
    rcases hM20 with ⟨hml20, rfl, hW20⟩ | ⟨hov20, rfl⟩
    case inr =>
      exfalso
      have := Nat.div_mul_le_self Q (2 ^ 224)
      omega
    simp only [Post.bind_ok']
    have hG20 := Ag.word hG19 hF20 (by omega)
    have t20_32 : W m20 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_32]
    have t20_64 : W m20 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_64]
    have t20_1056 : W m20 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1056]
    have t20_1088 : W m20 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1088]
    have t20_1120 : W m20 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), hW19]
    have t20_1184 : W m20 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1184]
    have t20_1216 : W m20 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1216]
    have t20_1248 : W m20 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1248]
    have t20_1280 : W m20 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1280]
    have z20 : W m20 M.wb = 0 := by rw [hG20.W (by n0_ag), z1]
    have p20 : W m20 (a.toNat + 32) = P := by rw [hG20.W (by n0_ag), a11]
    try clear t19_32
    try clear t19_64
    try clear t19_1056
    try clear t19_1088
    try clear hW19
    try clear t19_1152
    try clear t19_1184
    try clear t19_1216
    try clear t19_1248
    try clear t19_1280
    try clear hF20
    try clear z19
    try clear p19
    try clear hR19
    try clear hG19
    repeat sx_step
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m21, c21, rfl, hW21, hF21⟩
    simp only [Post.bind_ok']
    g0_norm hW21
    g0_norm hF21
    rw [hw, hW20] at hW21
    rw [hw] at hF21
    have hR21 : H.Rel m21 S := H.frame _ _ _ hR20 (fun x hx => hF21 x (by simp only [Own] at hx; omega))
    have hG21 := Ag.word hG20 (fun x _ hx => hF21 x hx) (by omega)
    have t21_32 : W m21 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_32]
    have t21_64 : W m21 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_64]
    have t21_1056 : W m21 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1056]
    have t21_1088 : W m21 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1088]
    have t21_1120 : W m21 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1120]
    have t21_1152 : W m21 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), hW20]
    have t21_1184 : W m21 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1184]
    have t21_1216 : W m21 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1216]
    have t21_1248 : W m21 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1248]
    have t21_1280 : W m21 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1280]
    have z21 : W m21 M.wb = 0 := by rw [hG21.W (by n0_ag), z1]
    have p21 : W m21 (a.toNat + 32) = P := by rw [hG21.W (by n0_ag), a11]
    try clear t20_32
    try clear t20_64
    try clear t20_1056
    try clear t20_1088
    try clear t20_1120
    try clear hW20
    try clear t20_1184
    try clear t20_1216
    try clear t20_1248
    try clear t20_1280
    try clear hF21
    try clear z20
    try clear p20
    try clear hR20
    try clear hG20
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m22, c22, rfl, hW22, hF22⟩
    simp only [Post.bind_ok']
    g0_norm hW22
    g0_norm hF22
    rw [hw] at hW22 hF22
    replace hW22 : W m22 (M.wb + 1056) = 2 ^ 256 - 1 := by rw [hW22]
    have hR22 : H.Rel m22 S := H.frame _ _ _ hR21 (fun x hx => hF22 x (by simp only [Own] at hx; omega))
    have hG22 := Ag.word hG21 (fun x _ hx => hF22 x hx) (by omega)
    have t22_32 : W m22 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_32]
    have t22_64 : W m22 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_64]
    have t22_96 : W m22 (M.wb + 96) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF22 x (by omega), hW21]
    have t22_1088 : W m22 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_1088]
    have t22_1120 : W m22 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_1120]
    have t22_1152 : W m22 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_1152]
    have t22_1184 : W m22 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_1184]
    have t22_1216 : W m22 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_1216]
    have t22_1248 : W m22 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_1248]
    have t22_1280 : W m22 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_1280]
    have z22 : W m22 M.wb = 0 := by rw [hG22.W (by n0_ag), z1]
    have p22 : W m22 (a.toNat + 32) = P := by rw [hG22.W (by n0_ag), a11]
    try clear t21_32
    try clear t21_64
    try clear hW21
    try clear t21_1056
    try clear t21_1088
    try clear t21_1120
    try clear t21_1152
    try clear t21_1184
    try clear t21_1216
    try clear t21_1248
    try clear t21_1280
    try clear hF22
    try clear z21
    try clear p21
    try clear hR21
    try clear hG21
    repeat sx_step
    refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m23, c23, rfl, hW23, hF23⟩
    simp only [Post.bind_ok']
    g0_norm hW23
    g0_norm hF23
    g0_norm_goal
    rw [hw, hW22, t22_64] at hW23
    rw [hw] at hF23
    rw [hw, hW22, t22_64]
    have hc23 : ¬ (2 ^ 256 - 1) < (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))) := by exact Nat.not_lt_of_le (Nat.le_sub_one_of_lt hL)
    simp only [hc23, decide_false]
    rw [sub_mod_of_le (Nat.sub_lt (by decide) Nat.one_pos) (Nat.le_sub_one_of_lt hL)] at hW23
    have hR23 : H.Rel m23 S := H.frame _ _ _ hR22 (fun x hx => hF23 x (by simp only [Own] at hx; omega))
    have hG23 := Ag.word hG22 (fun x _ hx => hF23 x hx) (by omega)
    have t23_32 : W m23 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_32]
    have t23_64 : W m23 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_64]
    have t23_96 : W m23 (M.wb + 96) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_96]
    have t23_1056 : W m23 (M.wb + 1056) = 2 ^ 256 - 1 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), hW22]
    have t23_1120 : W m23 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1120]
    have t23_1152 : W m23 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1152]
    have t23_1184 : W m23 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1184]
    have t23_1216 : W m23 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1216]
    have t23_1248 : W m23 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1248]
    have t23_1280 : W m23 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1280]
    have z23 : W m23 M.wb = 0 := by rw [hG23.W (by n0_ag), z1]
    have p23 : W m23 (a.toNat + 32) = P := by rw [hG23.W (by n0_ag), a11]
    try clear t22_32
    try clear t22_64
    try clear t22_96
    try clear hW22
    try clear t22_1088
    try clear t22_1120
    try clear t22_1152
    try clear t22_1184
    try clear t22_1216
    try clear t22_1248
    try clear t22_1280
    try clear hF23
    try clear z22
    try clear p22
    try clear hR22
    try clear hG22
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, t23_96, hW23]
    by_cases h5 : ((Q) / (2 ^ 224)) * (2 ^ 224) ≤ 2 ^ 256 - 1 - (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)))
    case neg =>
      simp only [cmpCode_ne_two, h5, ite_false]
      repeat sx_step
      refine ⟨0, m23, c23, rfl, rfl, ?_⟩
      rw [arith_cp7 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1, hQg]; exact hL)
        (by rw [A1, hQg]; exact h5)]
      exact ⟨rfl, hR23⟩
    simp only [cmpCode_ne_two, h5, ite_true]
    repeat sx_step
    refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m24, c24, rfl, hW24, hF24⟩
    simp only [Post.bind_ok']
    g0_norm hW24
    g0_norm hF24
    g0_norm_goal
    rw [hw, t23_96, t23_64] at hW24
    rw [hw] at hF24
    rw [hw, t23_96, t23_64]
    have hc24 : ¬ 2 ^ 256 ≤ (((Q) / (2 ^ 224)) * (2 ^ 224)) + (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))) := by exact Nat.not_le_of_lt (Nat.lt_of_le_of_lt (Nat.add_le_of_le_sub (Nat.le_sub_one_of_lt hL) h5) (Nat.sub_lt (by decide) Nat.one_pos))
    simp only [hc24, decide_false]
    rw [Nat.mod_eq_of_lt (Nat.lt_of_not_le hc24)] at hW24
    have hR24 : H.Rel m24 S := H.frame _ _ _ hR23 (fun x hx => hF24 x (by simp only [Own] at hx; omega))
    have hG24 := Ag.word hG23 (fun x _ hx => hF24 x hx) (by omega)
    have t24_32 : W m24 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_32]
    have t24_64 : W m24 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_64]
    have t24_96 : W m24 (M.wb + 96) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_96]
    have t24_1088 : W m24 (M.wb + 1088) = (2 ^ 256 - 1) - (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), hW23]
    have t24_1120 : W m24 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1120]
    have t24_1152 : W m24 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1152]
    have t24_1184 : W m24 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1184]
    have t24_1216 : W m24 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1216]
    have t24_1248 : W m24 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1248]
    have t24_1280 : W m24 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1280]
    have z24 : W m24 M.wb = 0 := by rw [hG24.W (by n0_ag), z1]
    have p24 : W m24 (a.toNat + 32) = P := by rw [hG24.W (by n0_ag), a11]
    try clear t23_32
    try clear t23_64
    try clear t23_96
    try clear t23_1056
    try clear hW23
    try clear t23_1120
    try clear t23_1152
    try clear t23_1184
    try clear t23_1216
    try clear t23_1248
    try clear t23_1280
    try clear hF24
    try clear z23
    try clear p23
    try clear hR23
    try clear hG23
    repeat sx_step
    refine (H.put _ S _ _ _ _ hR24 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m25, c25, rfl, hR25, hF25⟩
    simp only [Post.bind_ok']
    g0_norm hR25
    rw [hw, z24, hW24] at hR25
    repeat sx_step
    refine ⟨0, m25, c25, rfl, rfl, ?_⟩
    rw [arith_cp6 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1, hQg]; exact hL)
      (by rw [A1, hQg]; exact h5), A1, hQg]
    exact ⟨rfl, hR25⟩
  simp only [cmpCode_ne_zero, hp, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR3 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m4, c4, rfl, hR4, hW4, hF4⟩
  g0_norm hW4
  g0_norm hF4
  simp only [Post.bind_ok']
  rw [hw, p3, z3] at hW4
  rw [hw] at hF4
  have hG4 := Ag.word hG3 hF4 (by omega)
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by n0_ag), z1]
  have p4 : W m4 (a.toNat + 32) = P := by rw [hG4.W (by n0_ag), a11]
  try clear hW3
  try clear hF4
  try clear z3
  try clear p3
  try clear hR3
  try clear hG3
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m5, c5, rfl, hW5, hF5⟩
  simp only [Post.bind_ok']
  g0_norm hW5
  g0_norm hF5
  rw [hw] at hW5 hF5
  replace hW5 : W m5 (M.wb + 1088) = 1 := by rw [hW5]
  have hR5 : H.Rel m5 S := H.frame _ _ _ hR4 (fun x hx => hF5 x (by simp only [Own] at hx; omega))
  have hG5 := Ag.word hG4 (fun x _ hx => hF5 x hx) (by omega)
  have t5_1056 : W m5 (M.wb + 1056) = S.get (16, P, 0) := by rw [W_congr fun x h1 h2 => hF5 x (by omega), hW4]
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by n0_ag), z1]
  have p5 : W m5 (a.toNat + 32) = P := by rw [hG5.W (by n0_ag), a11]
  try clear hW4
  try clear hF5
  try clear z4
  try clear p4
  try clear hR4
  try clear hG4
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t5_1056, hW5]
  by_cases h16 : S.get (16, P, 0) = 1
  case neg =>
    simp only [arith_cmp_eq, h16, ite_false, reduceCtorEq]
    repeat sx_step
    refine ⟨6, m5, c5, rfl, rfl, ?_⟩
    rw [arith_cp2 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hp) (by rw [A1]; exact h16)]
    exact ⟨rfl, hR5⟩
  simp only [arith_cmp_eq, h16, ite_true]
  repeat sx_step
  have hpol : P < 2 ∨ S.get (16, P, 0) = 1 := Or.inr h16
  refine (H.get _ S _ _ _ _ hR5 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m6, c6, rfl, hR6, hW6, hF6⟩
  g0_norm hW6
  g0_norm hF6
  simp only [Post.bind_ok']
  rw [hw, z5] at hW6
  rw [hw] at hF6
  have hG6 := Ag.word hG5 hF6 (by omega)
  have t6_1088 : W m6 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF6 x (by simp only [Own]; omega) (by omega), hW5]
  have z6 : W m6 M.wb = 0 := by rw [hG6.W (by n0_ag), z1]
  have p6 : W m6 (a.toNat + 32) = P := by rw [hG6.W (by n0_ag), a11]
  try clear t5_1056
  try clear hW5
  try clear hF6
  try clear z5
  try clear p5
  try clear hR5
  try clear hG5
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
  simp only [Post.bind_ok']
  g0_norm hW7
  g0_norm hF7
  rw [hw] at hW7 hF7
  replace hW7 : W m7 (M.wb + 1088) = 1 := by rw [hW7]
  have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
  have hG7 := Ag.word hG6 (fun x _ hx => hF7 x hx) (by omega)
  have t7_1056 : W m7 (M.wb + 1056) = S.get (18, 0, 0) := by rw [W_congr fun x h1 h2 => hF7 x (by omega), hW6]
  have z7 : W m7 M.wb = 0 := by rw [hG7.W (by n0_ag), z1]
  have p7 : W m7 (a.toNat + 32) = P := by rw [hG7.W (by n0_ag), a11]
  try clear hW6
  try clear t6_1088
  try clear hF7
  try clear z6
  try clear p6
  try clear hR6
  try clear hG6
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t7_1056, hW7]
  by_cases h18 : S.get (18, 0, 0) = 1
  case neg =>
    simp only [arith_cmp_eq, h18, ite_false, reduceCtorEq]
    repeat sx_step
    refine (H.put _ S _ _ _ _ hR7 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hF8⟩
    simp only [Post.bind_ok']
    g0_norm hR8
    rw [hw, z7, p7] at hR8
    repeat sx_step
    refine ⟨0, m8, c8, rfl, rfl, ?_⟩
    rw [arith_cp3 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18, A1]
    exact ⟨rfl, hR8⟩
  simp only [arith_cmp_eq, h18, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR7 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hW8, hF8⟩
  g0_norm hW8
  g0_norm hF8
  simp only [Post.bind_ok']
  rw [hw, z7] at hW8
  rw [hw] at hF8
  have hG8 := Ag.word hG7 hF8 (by omega)
  have t8_1088 : W m8 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF8 x (by simp only [Own]; omega) (by omega), hW7]
  have z8 : W m8 M.wb = 0 := by rw [hG8.W (by n0_ag), z1]
  have p8 : W m8 (a.toNat + 32) = P := by rw [hG8.W (by n0_ag), a11]
  try clear t7_1056
  try clear hW7
  try clear hF8
  try clear z7
  try clear p7
  try clear hR7
  try clear hG7
  repeat sx_step
  have hQ : S.get (3, 0, 0) < 2 ^ 256 := hW8 ▸ W_lt _ _
  generalize hQg : S.get (3, 0, 0) = Q at hW8 hQ
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
  simp only [Post.bind_ok']
  g0_norm hW9
  g0_norm hF9
  rw [hw, hW8] at hW9
  rw [hw] at hF9
  have hR9 : H.Rel m9 S := H.frame _ _ _ hR8 (fun x hx => hF9 x (by simp only [Own] at hx; omega))
  have hG9 := Ag.word hG8 (fun x _ hx => hF9 x hx) (by omega)
  have t9_1056 : W m9 (M.wb + 1056) = Q := by rw [W_congr fun x h1 h2 => hF9 x (by omega), hW8]
  have t9_1088 : W m9 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF9 x (by omega), t8_1088]
  have z9 : W m9 M.wb = 0 := by rw [hG9.W (by n0_ag), z1]
  have p9 : W m9 (a.toNat + 32) = P := by rw [hG9.W (by n0_ag), a11]
  try clear hW8
  try clear t8_1088
  try clear hF9
  try clear z8
  try clear p8
  try clear hR8
  try clear hG8
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
  simp only [Post.bind_ok']
  g0_norm hW10
  g0_norm hF10
  rw [hw] at hW10 hF10
  replace hW10 : W m10 (M.wb + 1056) = 2 ^ 160 := by rw [hW10]
  have hR10 : H.Rel m10 S := H.frame _ _ _ hR9 (fun x hx => hF10 x (by simp only [Own] at hx; omega))
  have hG10 := Ag.word hG9 (fun x _ hx => hF10 x hx) (by omega)
  have t10_32 : W m10 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF10 x (by omega), hW9]
  have t10_1088 : W m10 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF10 x (by omega), t9_1088]
  have z10 : W m10 M.wb = 0 := by rw [hG10.W (by n0_ag), z1]
  have p10 : W m10 (a.toNat + 32) = P := by rw [hG10.W (by n0_ag), a11]
  try clear hW9
  try clear t9_1056
  try clear t9_1088
  try clear hF10
  try clear z9
  try clear p9
  try clear hR9
  try clear hG9
  repeat sx_step
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW10]
  repeat sx_step
  refine (H.div _ S _ _ _ hR10 ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · g0_norm_goal; rw [hw, hW10]; decide
  · n0_side
  rintro o τ ⟨rfl, m11, c11, rfl, hR11, hF11, hW11⟩
  simp only [Post.bind_ok']
  g0_norm hW11
  g0_norm hF11
  rw [hw, t10_32, hW10] at hW11
  rw [hw] at hF11
  have hG11 := Ag.word hG10 hF11 (by omega)
  have t11_32 : W m11 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), t10_32]
  have t11_1056 : W m11 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), hW10]
  have z11 : W m11 M.wb = 0 := by rw [hG11.W (by n0_ag), z1]
  have p11 : W m11 (a.toNat + 32) = P := by rw [hG11.W (by n0_ag), a11]
  try clear t10_32
  try clear hW10
  try clear t10_1088
  try clear hF11
  try clear z10
  try clear p10
  try clear hR10
  try clear hG10
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
  simp only [Post.bind_ok']
  g0_norm hW12
  g0_norm hF12
  rw [hw] at hW12 hF12
  replace hW12 : W m12 (M.wb + 1120) = 2 ^ 160 := by rw [hW12]
  have hR12 : H.Rel m12 S := H.frame _ _ _ hR11 (fun x hx => hF12 x (by simp only [Own] at hx; omega))
  have hG12 := Ag.word hG11 (fun x _ hx => hF12 x hx) (by omega)
  have t12_32 : W m12 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_32]
  have t12_1056 : W m12 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_1056]
  have t12_1088 : W m12 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF12 x (by omega), hW11]
  have z12 : W m12 M.wb = 0 := by rw [hG12.W (by n0_ag), z1]
  have p12 : W m12 (a.toNat + 32) = P := by rw [hG12.W (by n0_ag), a11]
  try clear t11_32
  try clear t11_1056
  try clear hW11
  try clear hF12
  try clear z11
  try clear p11
  try clear hR11
  try clear hG11
  repeat sx_step
  refine (H.mul _ S _ _ _ hR12 ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨m13, c13, rfl, hR13, hF13, hM13⟩
  g0_norm hF13
  g0_norm hM13
  rw [hw, t12_1088, hW12] at hM13
  rw [hw] at hF13
  rcases hM13 with ⟨hml13, rfl, hW13⟩ | ⟨hov13, rfl⟩
  case inr =>
    exfalso
    have := Nat.div_mul_le_self Q (2 ^ 160)
    omega
  simp only [Post.bind_ok']
  have hG13 := Ag.word hG12 hF13 (by omega)
  have t13_32 : W m13 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF13 x (by simp only [Own]; omega) (by omega), t12_32]
  have t13_1056 : W m13 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF13 x (by simp only [Own]; omega) (by omega), t12_1056]
  have t13_1088 : W m13 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF13 x (by simp only [Own]; omega) (by omega), t12_1088]
  have t13_1120 : W m13 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF13 x (by simp only [Own]; omega) (by omega), hW12]
  have z13 : W m13 M.wb = 0 := by rw [hG13.W (by n0_ag), z1]
  have p13 : W m13 (a.toNat + 32) = P := by rw [hG13.W (by n0_ag), a11]
  try clear t12_32
  try clear t12_1056
  try clear t12_1088
  try clear hW12
  try clear hF13
  try clear z12
  try clear p12
  try clear hR12
  try clear hG12
  repeat sx_step
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m14, c14, rfl, hW14, hF14⟩
  simp only [Post.bind_ok']
  g0_norm hW14
  g0_norm hF14
  g0_norm_goal
  rw [hw, t13_32, hW13] at hW14
  rw [hw] at hF14
  rw [hw, t13_32, hW13]
  have hc14 : ¬ (Q) < (((Q) / (2 ^ 160)) * (2 ^ 160)) := by exact Nat.not_lt_of_le (Nat.div_mul_le_self Q _)
  simp only [hc14, decide_false]
  rw [sub_mod_of_le (hQ) (Nat.div_mul_le_self Q (2 ^ 160))] at hW14
  have hR14 : H.Rel m14 S := H.frame _ _ _ hR13 (fun x hx => hF14 x (by simp only [Own] at hx; omega))
  have hG14 := Ag.word hG13 (fun x _ hx => hF14 x hx) (by omega)
  have t14_32 : W m14 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_32]
  have t14_1056 : W m14 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_1056]
  have t14_1088 : W m14 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_1088]
  have t14_1120 : W m14 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_1120]
  have t14_1152 : W m14 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF14 x (by omega), hW13]
  have z14 : W m14 M.wb = 0 := by rw [hG14.W (by n0_ag), z1]
  have p14 : W m14 (a.toNat + 32) = P := by rw [hG14.W (by n0_ag), a11]
  try clear t13_32
  try clear t13_1056
  try clear t13_1088
  try clear t13_1120
  try clear hW13
  try clear hF14
  try clear z13
  try clear p13
  try clear hR13
  try clear hG13
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m15, c15, rfl, hW15, hF15⟩
  simp only [Post.bind_ok']
  g0_norm hW15
  g0_norm hF15
  rw [hw] at hW15 hF15
  replace hW15 : W m15 (M.wb + 1216) = 2 ^ 160 := by rw [hW15]
  have hR15 : H.Rel m15 S := H.frame _ _ _ hR14 (fun x hx => hF15 x (by simp only [Own] at hx; omega))
  have hG15 := Ag.word hG14 (fun x _ hx => hF15 x hx) (by omega)
  have t15_32 : W m15 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_32]
  have t15_1056 : W m15 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1056]
  have t15_1088 : W m15 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1088]
  have t15_1120 : W m15 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1120]
  have t15_1152 : W m15 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1152]
  have t15_1184 : W m15 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF15 x (by omega), hW14]
  have z15 : W m15 M.wb = 0 := by rw [hG15.W (by n0_ag), z1]
  have p15 : W m15 (a.toNat + 32) = P := by rw [hG15.W (by n0_ag), a11]
  try clear t14_32
  try clear t14_1056
  try clear t14_1088
  try clear t14_1120
  try clear t14_1152
  try clear hW14
  try clear hF15
  try clear z14
  try clear p14
  try clear hR14
  try clear hG14
  repeat sx_step
  refine (H.mul _ S _ _ _ hR15 ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨m16, c16, rfl, hR16, hF16, hM16⟩
  g0_norm hF16
  g0_norm hM16
  rw [hw, p15, hW15] at hM16
  rw [hw] at hF16
  rcases hM16 with ⟨hml16, rfl, hW16⟩ | ⟨hov16, rfl⟩
  case inr =>
    simp only [Post.bind_ok']
    repeat sx_step
    refine ⟨_, m16, c16, rfl, rfl, ?_⟩
    rw [arith_cp4 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1]; exact hov16)]
    rfl
  simp only [Post.bind_ok']
  have hG16 := Ag.word hG15 hF16 (by omega)
  have t16_32 : W m16 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF16 x (by simp only [Own]; omega) (by omega), t15_32]
  have t16_1056 : W m16 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF16 x (by simp only [Own]; omega) (by omega), t15_1056]
  have t16_1088 : W m16 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF16 x (by simp only [Own]; omega) (by omega), t15_1088]
  have t16_1120 : W m16 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF16 x (by simp only [Own]; omega) (by omega), t15_1120]
  have t16_1152 : W m16 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF16 x (by simp only [Own]; omega) (by omega), t15_1152]
  have t16_1184 : W m16 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF16 x (by simp only [Own]; omega) (by omega), t15_1184]
  have t16_1216 : W m16 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF16 x (by simp only [Own]; omega) (by omega), hW15]
  have z16 : W m16 M.wb = 0 := by rw [hG16.W (by n0_ag), z1]
  have p16 : W m16 (a.toNat + 32) = P := by rw [hG16.W (by n0_ag), a11]
  try clear t15_32
  try clear t15_1056
  try clear t15_1088
  try clear t15_1120
  try clear t15_1152
  try clear t15_1184
  try clear hW15
  try clear hF16
  try clear z15
  try clear p15
  try clear hR15
  try clear hG15
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m17, c17, rfl, hW17, hF17⟩
  simp only [Post.bind_ok']
  g0_norm hW17
  g0_norm hF17
  g0_norm_goal
  rw [hw, t16_1184, hW16] at hW17
  rw [hw] at hF17
  rw [hw, t16_1184, hW16]
  by_cases hc17 : 2 ^ 256 ≤ ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))
  case pos =>
    simp only [hc17, decide_true, bool_ne_zero, ite_true]
    repeat sx_step
    refine ⟨_, m17, c17, rfl, rfl, ?_⟩
    rw [arith_cp5 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1]; exact hml16)
      (by rw [A1, hQg]; exact hc17)]
    rfl
  simp only [hc17, decide_false]
  rw [Nat.mod_eq_of_lt (Nat.lt_of_not_le hc17)] at hW17
  have hR17 : H.Rel m17 S := H.frame _ _ _ hR16 (fun x hx => hF17 x (by simp only [Own] at hx; omega))
  have hG17 := Ag.word hG16 (fun x _ hx => hF17 x hx) (by omega)
  have t17_32 : W m17 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_32]
  have t17_1056 : W m17 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1056]
  have t17_1088 : W m17 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1088]
  have t17_1120 : W m17 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1120]
  have t17_1152 : W m17 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1152]
  have t17_1184 : W m17 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1184]
  have t17_1216 : W m17 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF17 x (by omega), t16_1216]
  have t17_1248 : W m17 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF17 x (by omega), hW16]
  have z17 : W m17 M.wb = 0 := by rw [hG17.W (by n0_ag), z1]
  have p17 : W m17 (a.toNat + 32) = P := by rw [hG17.W (by n0_ag), a11]
  try clear t16_32
  try clear t16_1056
  try clear t16_1088
  try clear t16_1120
  try clear t16_1152
  try clear t16_1184
  try clear t16_1216
  try clear hW16
  try clear hF17
  try clear z16
  try clear p16
  try clear hR16
  try clear hG16
  repeat sx_step
  have hL : ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) < 2 ^ 256 := Nat.lt_of_not_le hc17
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m18, c18, rfl, hW18, hF18⟩
  simp only [Post.bind_ok']
  g0_norm hW18
  g0_norm hF18
  rw [hw, hW17] at hW18
  rw [hw] at hF18
  have hR18 : H.Rel m18 S := H.frame _ _ _ hR17 (fun x hx => hF18 x (by simp only [Own] at hx; omega))
  have hG18 := Ag.word hG17 (fun x _ hx => hF18 x hx) (by omega)
  have t18_32 : W m18 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_32]
  have t18_1056 : W m18 (M.wb + 1056) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_1056]
  have t18_1088 : W m18 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_1088]
  have t18_1120 : W m18 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_1120]
  have t18_1152 : W m18 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_1152]
  have t18_1184 : W m18 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_1184]
  have t18_1216 : W m18 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_1216]
  have t18_1248 : W m18 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF18 x (by omega), t17_1248]
  have t18_1280 : W m18 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF18 x (by omega), hW17]
  have z18 : W m18 M.wb = 0 := by rw [hG18.W (by n0_ag), z1]
  have p18 : W m18 (a.toNat + 32) = P := by rw [hG18.W (by n0_ag), a11]
  try clear t17_32
  try clear t17_1056
  try clear t17_1088
  try clear t17_1120
  try clear t17_1152
  try clear t17_1184
  try clear t17_1216
  try clear t17_1248
  try clear hW17
  try clear hF18
  try clear z17
  try clear p17
  try clear hR17
  try clear hG17
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m19, c19, rfl, hW19, hF19⟩
  simp only [Post.bind_ok']
  g0_norm hW19
  g0_norm hF19
  rw [hw] at hW19 hF19
  replace hW19 : W m19 (M.wb + 1056) = 2 ^ 224 := by rw [hW19]
  have hR19 : H.Rel m19 S := H.frame _ _ _ hR18 (fun x hx => hF19 x (by simp only [Own] at hx; omega))
  have hG19 := Ag.word hG18 (fun x _ hx => hF19 x hx) (by omega)
  have t19_32 : W m19 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_32]
  have t19_64 : W m19 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), hW18]
  have t19_1088 : W m19 (M.wb + 1088) = (Q) / (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1088]
  have t19_1120 : W m19 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1120]
  have t19_1152 : W m19 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1152]
  have t19_1184 : W m19 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1184]
  have t19_1216 : W m19 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1216]
  have t19_1248 : W m19 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1248]
  have t19_1280 : W m19 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF19 x (by omega), t18_1280]
  have z19 : W m19 M.wb = 0 := by rw [hG19.W (by n0_ag), z1]
  have p19 : W m19 (a.toNat + 32) = P := by rw [hG19.W (by n0_ag), a11]
  try clear t18_32
  try clear hW18
  try clear t18_1056
  try clear t18_1088
  try clear t18_1120
  try clear t18_1152
  try clear t18_1184
  try clear t18_1216
  try clear t18_1248
  try clear t18_1280
  try clear hF19
  try clear z18
  try clear p18
  try clear hR18
  try clear hG18
  repeat sx_step
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW19]
  repeat sx_step
  refine (H.div _ S _ _ _ hR19 ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · g0_norm_goal; rw [hw, hW19]; decide
  · n0_side
  rintro o τ ⟨rfl, m20, c20, rfl, hR20, hF20, hW20⟩
  simp only [Post.bind_ok']
  g0_norm hW20
  g0_norm hF20
  rw [hw, t19_32, hW19] at hW20
  rw [hw] at hF20
  have hG20 := Ag.word hG19 hF20 (by omega)
  have t20_32 : W m20 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_32]
  have t20_64 : W m20 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_64]
  have t20_1056 : W m20 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), hW19]
  have t20_1120 : W m20 (M.wb + 1120) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1120]
  have t20_1152 : W m20 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1152]
  have t20_1184 : W m20 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1184]
  have t20_1216 : W m20 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1216]
  have t20_1248 : W m20 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1248]
  have t20_1280 : W m20 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF20 x (by simp only [Own]; omega) (by omega), t19_1280]
  have z20 : W m20 M.wb = 0 := by rw [hG20.W (by n0_ag), z1]
  have p20 : W m20 (a.toNat + 32) = P := by rw [hG20.W (by n0_ag), a11]
  try clear t19_32
  try clear t19_64
  try clear hW19
  try clear t19_1088
  try clear t19_1120
  try clear t19_1152
  try clear t19_1184
  try clear t19_1216
  try clear t19_1248
  try clear t19_1280
  try clear hF20
  try clear z19
  try clear p19
  try clear hR19
  try clear hG19
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m21, c21, rfl, hW21, hF21⟩
  simp only [Post.bind_ok']
  g0_norm hW21
  g0_norm hF21
  rw [hw] at hW21 hF21
  replace hW21 : W m21 (M.wb + 1120) = 2 ^ 224 := by rw [hW21]
  have hR21 : H.Rel m21 S := H.frame _ _ _ hR20 (fun x hx => hF21 x (by simp only [Own] at hx; omega))
  have hG21 := Ag.word hG20 (fun x _ hx => hF21 x hx) (by omega)
  have t21_32 : W m21 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_32]
  have t21_64 : W m21 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_64]
  have t21_1056 : W m21 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1056]
  have t21_1088 : W m21 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), hW20]
  have t21_1152 : W m21 (M.wb + 1152) = ((Q) / (2 ^ 160)) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1152]
  have t21_1184 : W m21 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1184]
  have t21_1216 : W m21 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1216]
  have t21_1248 : W m21 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1248]
  have t21_1280 : W m21 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1280]
  have z21 : W m21 M.wb = 0 := by rw [hG21.W (by n0_ag), z1]
  have p21 : W m21 (a.toNat + 32) = P := by rw [hG21.W (by n0_ag), a11]
  try clear t20_32
  try clear t20_64
  try clear t20_1056
  try clear hW20
  try clear t20_1120
  try clear t20_1152
  try clear t20_1184
  try clear t20_1216
  try clear t20_1248
  try clear t20_1280
  try clear hF21
  try clear z20
  try clear p20
  try clear hR20
  try clear hG20
  repeat sx_step
  refine (H.mul _ S _ _ _ hR21 ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨m22, c22, rfl, hR22, hF22, hM22⟩
  g0_norm hF22
  g0_norm hM22
  rw [hw, t21_1088, hW21] at hM22
  rw [hw] at hF22
  rcases hM22 with ⟨hml22, rfl, hW22⟩ | ⟨hov22, rfl⟩
  case inr =>
    exfalso
    have := Nat.div_mul_le_self Q (2 ^ 224)
    omega
  simp only [Post.bind_ok']
  have hG22 := Ag.word hG21 hF22 (by omega)
  have t22_32 : W m22 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_32]
  have t22_64 : W m22 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_64]
  have t22_1056 : W m22 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_1056]
  have t22_1088 : W m22 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_1088]
  have t22_1120 : W m22 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), hW21]
  have t22_1184 : W m22 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_1184]
  have t22_1216 : W m22 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_1216]
  have t22_1248 : W m22 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_1248]
  have t22_1280 : W m22 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF22 x (by simp only [Own]; omega) (by omega), t21_1280]
  have z22 : W m22 M.wb = 0 := by rw [hG22.W (by n0_ag), z1]
  have p22 : W m22 (a.toNat + 32) = P := by rw [hG22.W (by n0_ag), a11]
  try clear t21_32
  try clear t21_64
  try clear t21_1056
  try clear t21_1088
  try clear hW21
  try clear t21_1152
  try clear t21_1184
  try clear t21_1216
  try clear t21_1248
  try clear t21_1280
  try clear hF22
  try clear z21
  try clear p21
  try clear hR21
  try clear hG21
  repeat sx_step
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m23, c23, rfl, hW23, hF23⟩
  simp only [Post.bind_ok']
  g0_norm hW23
  g0_norm hF23
  rw [hw, hW22] at hW23
  rw [hw] at hF23
  have hR23 : H.Rel m23 S := H.frame _ _ _ hR22 (fun x hx => hF23 x (by simp only [Own] at hx; omega))
  have hG23 := Ag.word hG22 (fun x _ hx => hF23 x hx) (by omega)
  have t23_32 : W m23 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_32]
  have t23_64 : W m23 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_64]
  have t23_1056 : W m23 (M.wb + 1056) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1056]
  have t23_1088 : W m23 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1088]
  have t23_1120 : W m23 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1120]
  have t23_1152 : W m23 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), hW22]
  have t23_1184 : W m23 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1184]
  have t23_1216 : W m23 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1216]
  have t23_1248 : W m23 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1248]
  have t23_1280 : W m23 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_1280]
  have z23 : W m23 M.wb = 0 := by rw [hG23.W (by n0_ag), z1]
  have p23 : W m23 (a.toNat + 32) = P := by rw [hG23.W (by n0_ag), a11]
  try clear t22_32
  try clear t22_64
  try clear t22_1056
  try clear t22_1088
  try clear t22_1120
  try clear hW22
  try clear t22_1184
  try clear t22_1216
  try clear t22_1248
  try clear t22_1280
  try clear hF23
  try clear z22
  try clear p22
  try clear hR22
  try clear hG22
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m24, c24, rfl, hW24, hF24⟩
  simp only [Post.bind_ok']
  g0_norm hW24
  g0_norm hF24
  rw [hw] at hW24 hF24
  replace hW24 : W m24 (M.wb + 1056) = 2 ^ 256 - 1 := by rw [hW24]
  have hR24 : H.Rel m24 S := H.frame _ _ _ hR23 (fun x hx => hF24 x (by simp only [Own] at hx; omega))
  have hG24 := Ag.word hG23 (fun x _ hx => hF24 x hx) (by omega)
  have t24_32 : W m24 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_32]
  have t24_64 : W m24 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_64]
  have t24_96 : W m24 (M.wb + 96) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), hW23]
  have t24_1088 : W m24 (M.wb + 1088) = (Q) / (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1088]
  have t24_1120 : W m24 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1120]
  have t24_1152 : W m24 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1152]
  have t24_1184 : W m24 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1184]
  have t24_1216 : W m24 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1216]
  have t24_1248 : W m24 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1248]
  have t24_1280 : W m24 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_1280]
  have z24 : W m24 M.wb = 0 := by rw [hG24.W (by n0_ag), z1]
  have p24 : W m24 (a.toNat + 32) = P := by rw [hG24.W (by n0_ag), a11]
  try clear t23_32
  try clear t23_64
  try clear hW23
  try clear t23_1056
  try clear t23_1088
  try clear t23_1120
  try clear t23_1152
  try clear t23_1184
  try clear t23_1216
  try clear t23_1248
  try clear t23_1280
  try clear hF24
  try clear z23
  try clear p23
  try clear hR23
  try clear hG23
  repeat sx_step
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m25, c25, rfl, hW25, hF25⟩
  simp only [Post.bind_ok']
  g0_norm hW25
  g0_norm hF25
  g0_norm_goal
  rw [hw, hW24, t24_64] at hW25
  rw [hw] at hF25
  rw [hw, hW24, t24_64]
  have hc25 : ¬ (2 ^ 256 - 1) < (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))) := by exact Nat.not_lt_of_le (Nat.le_sub_one_of_lt hL)
  simp only [hc25, decide_false]
  rw [sub_mod_of_le (Nat.sub_lt (by decide) Nat.one_pos) (Nat.le_sub_one_of_lt hL)] at hW25
  have hR25 : H.Rel m25 S := H.frame _ _ _ hR24 (fun x hx => hF25 x (by simp only [Own] at hx; omega))
  have hG25 := Ag.word hG24 (fun x _ hx => hF25 x hx) (by omega)
  have t25_32 : W m25 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_32]
  have t25_64 : W m25 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_64]
  have t25_96 : W m25 (M.wb + 96) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_96]
  have t25_1056 : W m25 (M.wb + 1056) = 2 ^ 256 - 1 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), hW24]
  have t25_1120 : W m25 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_1120]
  have t25_1152 : W m25 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_1152]
  have t25_1184 : W m25 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_1184]
  have t25_1216 : W m25 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_1216]
  have t25_1248 : W m25 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_1248]
  have t25_1280 : W m25 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_1280]
  have z25 : W m25 M.wb = 0 := by rw [hG25.W (by n0_ag), z1]
  have p25 : W m25 (a.toNat + 32) = P := by rw [hG25.W (by n0_ag), a11]
  try clear t24_32
  try clear t24_64
  try clear t24_96
  try clear hW24
  try clear t24_1088
  try clear t24_1120
  try clear t24_1152
  try clear t24_1184
  try clear t24_1216
  try clear t24_1248
  try clear t24_1280
  try clear hF25
  try clear z24
  try clear p24
  try clear hR24
  try clear hG24
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t25_96, hW25]
  by_cases h5 : ((Q) / (2 ^ 224)) * (2 ^ 224) ≤ 2 ^ 256 - 1 - (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)))
  case neg =>
    simp only [cmpCode_ne_two, h5, ite_false]
    repeat sx_step
    refine ⟨0, m25, c25, rfl, rfl, ?_⟩
    rw [arith_cp7 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1, hQg]; exact hL)
      (by rw [A1, hQg]; exact h5)]
    exact ⟨rfl, hR25⟩
  simp only [cmpCode_ne_two, h5, ite_true]
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m26, c26, rfl, hW26, hF26⟩
  simp only [Post.bind_ok']
  g0_norm hW26
  g0_norm hF26
  g0_norm_goal
  rw [hw, t25_96, t25_64] at hW26
  rw [hw] at hF26
  rw [hw, t25_96, t25_64]
  have hc26 : ¬ 2 ^ 256 ≤ (((Q) / (2 ^ 224)) * (2 ^ 224)) + (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))) := by exact Nat.not_le_of_lt (Nat.lt_of_le_of_lt (Nat.add_le_of_le_sub (Nat.le_sub_one_of_lt hL) h5) (Nat.sub_lt (by decide) Nat.one_pos))
  simp only [hc26, decide_false]
  rw [Nat.mod_eq_of_lt (Nat.lt_of_not_le hc26)] at hW26
  have hR26 : H.Rel m26 S := H.frame _ _ _ hR25 (fun x hx => hF26 x (by simp only [Own] at hx; omega))
  have hG26 := Ag.word hG25 (fun x _ hx => hF26 x hx) (by omega)
  have t26_32 : W m26 (M.wb + 32) = Q := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_32]
  have t26_64 : W m26 (M.wb + 64) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_64]
  have t26_96 : W m26 (M.wb + 96) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_96]
  have t26_1088 : W m26 (M.wb + 1088) = (2 ^ 256 - 1) - (((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160))) := by rw [W_congr fun x h1 h2 => hF26 x (by omega), hW25]
  have t26_1120 : W m26 (M.wb + 1120) = 2 ^ 224 := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_1120]
  have t26_1152 : W m26 (M.wb + 1152) = ((Q) / (2 ^ 224)) * (2 ^ 224) := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_1152]
  have t26_1184 : W m26 (M.wb + 1184) = (Q) - (((Q) / (2 ^ 160)) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_1184]
  have t26_1216 : W m26 (M.wb + 1216) = 2 ^ 160 := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_1216]
  have t26_1248 : W m26 (M.wb + 1248) = (P) * (2 ^ 160) := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_1248]
  have t26_1280 : W m26 (M.wb + 1280) = ((Q) - (((Q) / (2 ^ 160)) * (2 ^ 160))) + ((P) * (2 ^ 160)) := by rw [W_congr fun x h1 h2 => hF26 x (by omega), t25_1280]
  have z26 : W m26 M.wb = 0 := by rw [hG26.W (by n0_ag), z1]
  have p26 : W m26 (a.toNat + 32) = P := by rw [hG26.W (by n0_ag), a11]
  try clear t25_32
  try clear t25_64
  try clear t25_96
  try clear t25_1056
  try clear hW25
  try clear t25_1120
  try clear t25_1152
  try clear t25_1184
  try clear t25_1216
  try clear t25_1248
  try clear t25_1280
  try clear hF26
  try clear z25
  try clear p25
  try clear hR25
  try clear hG25
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR26 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m27, c27, rfl, hR27, hF27⟩
  simp only [Post.bind_ok']
  g0_norm hR27
  rw [hw, z26, hW26] at hR27
  repeat sx_step
  refine ⟨0, m27, c27, rfl, rfl, ?_⟩
  rw [arith_cp6 _ _ _ (by rw [A0]; exact h0) (by rw [A1]; exact hpol) h18 (hQg ▸ hQ) (by rw [A1, hQg]; exact hL)
    (by rw [A1, hQg]; exact h5), A1, hQg]
  exact ⟨rfl, hR27⟩

/-! get_pending_rewards -/

macro "arith_spec_all" : tactic => `(tactic| simp only [Ledger.runOp, arith_u128, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds, Ledger.upd,
      Ledger.W256, Ledger.W128, arith_bind_ok, arith_bind_err, Nat.reducePow, decide_eq_true_eq, decide_eq_false_iff_not,
      ite_true, ite_false, reduceIte, Bool.false_and, Bool.false_eq_true, Bool.true_and, ne_eq, not_false_eq_true,
      not_true_eq_false, ge_iff_le, Nat.reduceEqDiff, Nat.reduceLeDiff, Nat.reduceSub, Nat.reduceAdd,
      Nat.reduceMul, Nat.reduceDiv, Nat.reduceLT, and_true, true_and, and_false, false_and, *])

/-- The ledger's get_pending_rewards for account A, as a function of the cells it reads. -/
def arith_prL (S : Ledger.Store) (A : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (24, A, 0) = A then
    if S.get (29, 0, 0) = 1 ∧ S.get (5, A, 0) ≠ 0 then
      if S.get (26, A, 0) ≤ S.get (10, 0, 0) then
        if 1 ≤ S.get (10, 0, 0) - S.get (26, A, 0) then
          if S.get (5, A, 0) ≤ (2 ^ 256 - 1) / (S.get (10, 0, 0) - S.get (26, A, 0)) then
            if S.get (27, A, 0) ≤ 2 ^ 256 - 1 - S.get (5, A, 0) * (S.get (10, 0, 0) - S.get (26, A, 0)) / 10 ^ 18 then
              if S.get (27, A, 0) + S.get (5, A, 0) * (S.get (10, 0, 0) - S.get (26, A, 0)) / 10 ^ 18 ≤ 2 ^ 128 - 1 then
                (.ok, S.set (11, 0, 0)
                  (S.get (27, A, 0) + S.get (5, A, 0) * (S.get (10, 0, 0) - S.get (26, A, 0)) / 10 ^ 18))
              else (.stop (.revert "UnderOverflow"), S)
            else (.stop (.revert "UnderOverflow"), S)
          else (.stop (.revert "UnderOverflow"), S)
        else if S.get (27, A, 0) ≤ 2 ^ 128 - 1 then (.ok, S.set (11, 0, 0) (S.get (27, A, 0)))
          else (.stop (.revert "UnderOverflow"), S)
      else (.stop (.revert "UnderOverflow"), S)
    else if S.get (27, A, 0) ≤ 2 ^ 128 - 1 then (.ok, S.set (11, 0, 0) (S.get (27, A, 0)))
      else (.stop (.revert "UnderOverflow"), S)
  else if S.get (27, A, 0) ≤ 2 ^ 128 - 1 then (.ok, S.set (11, 0, 0) (S.get (27, A, 0)))
    else (.stop (.revert "UnderOverflow"), S)

set_option maxRecDepth 100000 in
theorem arith_pr_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip20_node op_get_pending_rewards args arrs S = arith_prL S (args 0) := by
  unfold arith_prL
  simp only [op_get_pending_rewards]
  have u128 : (2 : Nat) ^ 128 - 1 = 340282366920938463463374607431768211455 := by decide
  have umax : (2 : Nat) ^ 256 - 1 =
    115792089237316195423570985008687907853269984665640564039457584007913129639935 := by decide
  generalize hl0 : S.get (26, args 0, 0) = l0
  generalize hl1 : S.get (27, args 0, 0) = l1
  generalize hl2 : S.get (5, args 0, 0) = l2
  generalize hl3 : S.get (10, 0, 0) = l3
  rw [u128, umax]
  by_cases c1 : S.get (24, args 0, 0) = args 0
  case neg =>
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455 <;> arith_spec_all
  by_cases c2 : S.get (29, 0, 0) = 1
  case neg =>
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455 <;> arith_spec_all
  by_cases c3 : l2 = 0
  case pos =>
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455 <;> arith_spec_all
  by_cases c5 : l0 ≤ l3
  case neg => arith_spec_all
  by_cases c6 : 1 ≤ l3 - l0
  case neg =>
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455 <;> arith_spec_all
  have c6' : l3 - l0 ≠ 0 := by omega
  by_cases c7 : l2 ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 / (l3 - l0)
  case neg => arith_spec_all
  have m1 : l2 * (l3 - l0) ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 :=
    Nat.le_trans (Nat.mul_le_mul_right _ c7) (Nat.div_mul_le_self _ _)
  have m2 : l2 * (l3 - l0) < 115792089237316195423570985008687907853269984665640564039457584007913129639936 := by
    omega
  have m3 : l2 * (l3 - l0) / 1000000000000000000 ≤
      115792089237316195423570985008687907853269984665640564039457584007913129639935 :=
    Nat.le_trans (Nat.div_le_self _ _) m1
  by_cases c8 : l1 ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 -
      l2 * (l3 - l0) / 1000000000000000000
  case neg => arith_spec_all
  have m4 : l1 + l2 * (l3 - l0) / 1000000000000000000 <
      115792089237316195423570985008687907853269984665640564039457584007913129639936 := by omega
  by_cases c9 : l1 + l2 * (l3 - l0) / 1000000000000000000 ≤ 340282366920938463463374607431768211455 <;>
    arith_spec_all

/-- A fact kept from omega (which chokes on / and - facts): unfold to use it. -/
@[irreducible] def arith_hide (p : Prop) : Prop := p

set_option maxHeartbeats 1000000 in
set_option maxRecDepth 100000 in
theorem get_pending_rewards_refines {E : Env} (M : Mod E) (F : Fns E) {a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_get_pending_rewards" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node op_get_pending_rewards (argv σ.mem a.toNat) arrs S)) := by
  have hw := M.w_toNat
  obtain ⟨⟨ha1, ha2, ha3⟩, hj1, hj2⟩ := hA
  have hwd : InData E M.wb 1312 := M.data
  have hfd : InData E M.fl 8 := M.dataF
  have hfj : M.fl + 8 ≤ M.wb ∨ M.wb + 1312 ≤ M.fl := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  generalize hA0 : W σ.mem a.toNat = A at A0
  generalize hargs : argv σ.mem a.toNat = args at A0 ⊢
  apply sx_call F.get_pending_rewards rfl (by omega)
  simp only [g0_tlg_tip20_node_get_pending_rewards]
  apply sx_decl_call'; sx_red
  refine (ws_spec M _ ?_ ?_).mono ?_
  · exact hI
  · dsimp only; omega
  rintro o τ ⟨rfl, m1, rfl, hC1, hF1, hX1⟩
  simp only [Post.bind_ok']
  have hR1 : H.Rel m1 S := H.frame _ _ _ hR (fun x hx => hX1 x (by simp only [Own] at hx; omega)
    (by simp only [Own] at hx; omega))
  have z1 : W m1 M.wb = 0 := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hz]
  have a01 : W m1 a.toNat = A := by rw [W_congr fun x h1 h2 => hX1 x (by omega) (by omega), hA0]
  have hG1 := Ag.refl (Own M.wb M.fl a.toNat) M.wb m1
  clear hC1 hX1 hF1
  repeat sx_step
  -- get(w + 1056, opted-in recipient, a, w)
  refine (H.get _ S _ _ _ _ hR1 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m2, c2, rfl, hR2, hW2, hF2⟩
  g0_norm hW2
  g0_norm hF2
  simp only [Post.bind_ok']
  rw [hw, a01, z1] at hW2
  rw [hw] at hF2
  have hG2 := Ag.word hG1 hF2 (by omega)
  have z2 : W m2 M.wb = 0 := by rw [hG2.W (by n0_ag), z1]
  have p2 : W m2 a.toNat = A := by rw [hG2.W (by n0_ag), a01]
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2, p2]
  clear hF2
  by_cases c1 : S.get (24, A, 0) = A
  case neg =>
    simp only [arith_cmp_eq, c1, ite_false, reduceCtorEq]
    repeat sx_step
    refine (H.get _ S _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
    g0_norm hW3
    g0_norm hF3
    simp only [Post.bind_ok']
    rw [hw, p2, z2] at hW3
    rw [hw] at hF3
    have hG3 := Ag.word hG2 hF3 (by omega)
    have z3 : W m3 M.wb = 0 := by rw [hG3.W (by n0_ag), z1]
    have p3 : W m3 (a.toNat) = A := by rw [hG3.W (by n0_ag), a01]
    try clear hF3
    try clear z2
    try clear p2
    try clear hR2
    try clear hG2
    repeat sx_step
    have l0lt : S.get (26, A, 0) < 2 ^ 256 := hW3 ▸ W_lt _ _
    generalize hl0 : S.get (26, A, 0) = l0 at hW3 l0lt
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
    simp only [Post.bind_ok']
    g0_norm hW4
    g0_norm hF4
    rw [hw, hW3] at hW4
    rw [hw] at hF4
    have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
    have hG4 := Ag.word hG3 (fun x _ hx => hF4 x hx) (by omega)
    have t4_1056 : W m4 (M.wb + 1056) = l0 := by rw [W_congr fun x h1 h2 => hF4 x (by omega), hW3]
    have z4 : W m4 M.wb = 0 := by rw [hG4.W (by n0_ag), z1]
    have p4 : W m4 (a.toNat) = A := by rw [hG4.W (by n0_ag), a01]
    try clear hW3
    try clear hF4
    try clear z3
    try clear p3
    try clear hR3
    try clear hG3
    repeat sx_step
    refine (H.get _ S _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
    g0_norm hW5
    g0_norm hF5
    simp only [Post.bind_ok']
    rw [hw, p4, z4] at hW5
    rw [hw] at hF5
    have hG5 := Ag.word hG4 hF5 (by omega)
    have t5_224 : W m5 (M.wb + 224) = l0 := by rw [W_congr fun x h1 h2 => hF5 x (by simp only [Own]; omega) (by omega), hW4]
    have z5 : W m5 M.wb = 0 := by rw [hG5.W (by n0_ag), z1]
    have p5 : W m5 (a.toNat) = A := by rw [hG5.W (by n0_ag), a01]
    try clear hW4
    try clear t4_1056
    try clear hF5
    try clear z4
    try clear p4
    try clear hR4
    try clear hG4
    repeat sx_step
    have l1lt : S.get (27, A, 0) < 2 ^ 256 := hW5 ▸ W_lt _ _
    generalize hl1 : S.get (27, A, 0) = l1 at hW5 l1lt
    refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
    simp only [Post.bind_ok']
    g0_norm hW6
    g0_norm hF6
    rw [hw, hW5] at hW6
    rw [hw] at hF6
    have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
    have hG6 := Ag.word hG5 (fun x _ hx => hF6 x hx) (by omega)
    have t6_224 : W m6 (M.wb + 224) = l0 := by rw [W_congr fun x h1 h2 => hF6 x (by omega), t5_224]
    have t6_1056 : W m6 (M.wb + 1056) = l1 := by rw [W_congr fun x h1 h2 => hF6 x (by omega), hW5]
    have z6 : W m6 M.wb = 0 := by rw [hG6.W (by n0_ag), z1]
    have p6 : W m6 (a.toNat) = A := by rw [hG6.W (by n0_ag), a01]
    try clear t5_224
    try clear hW5
    try clear hF6
    try clear z5
    try clear p5
    try clear hR5
    try clear hG5
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m7, c7, rfl, hW7, hF7⟩
    simp only [Post.bind_ok']
    g0_norm hW7
    g0_norm hF7
    rw [hw] at hW7 hF7
    replace hW7 : W m7 (M.wb + 1056) = 340282366920938463463374607431768211455 := by rw [hW7]
    have hR7 : H.Rel m7 S := H.frame _ _ _ hR6 (fun x hx => hF7 x (by simp only [Own] at hx; omega))
    have hG7 := Ag.word hG6 (fun x _ hx => hF7 x hx) (by omega)
    have t7_224 : W m7 (M.wb + 224) = l0 := by rw [W_congr fun x h1 h2 => hF7 x (by omega), t6_224]
    have t7_256 : W m7 (M.wb + 256) = l1 := by rw [W_congr fun x h1 h2 => hF7 x (by omega), hW6]
    have z7 : W m7 M.wb = 0 := by rw [hG7.W (by n0_ag), z1]
    have p7 : W m7 (a.toNat) = A := by rw [hG7.W (by n0_ag), a01]
    try clear t6_224
    try clear hW6
    try clear t6_1056
    try clear hF7
    try clear z6
    try clear p6
    try clear hR6
    try clear hG6
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, t7_256, hW7]
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455
    case neg =>
      simp only [cmpCode_ne_two, c4, ite_false]
      repeat sx_step
      refine ⟨1, m7, c7, rfl, rfl, ?_⟩
      rw [arith_pr_run, A0]
      simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, c1, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
      first | exact hR7 | exact ⟨rfl, hR7⟩
    simp only [cmpCode_ne_two, c4, ite_true]
    repeat sx_step
    refine (H.put _ S _ _ _ _ hR7 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m8, c8, rfl, hR8, hF8⟩
    simp only [Post.bind_ok']
    g0_norm hR8
    rw [hw, z7, t7_256] at hR8
    repeat sx_step
    refine ⟨0, m8, c8, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, c1, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR8 | exact ⟨rfl, hR8⟩
  simp only [arith_cmp_eq, c1, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR2 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hW3, hF3⟩
  g0_norm hW3
  g0_norm hF3
  simp only [Post.bind_ok']
  rw [hw, p2, z2] at hW3
  rw [hw] at hF3
  have hG3 := Ag.word hG2 hF3 (by omega)
  have z3 : W m3 M.wb = 0 := by rw [hG3.W (by n0_ag), z1]
  have p3 : W m3 (a.toNat) = A := by rw [hG3.W (by n0_ag), a01]
  try clear hF3
  try clear z2
  try clear p2
  try clear hR2
  try clear hG2
  repeat sx_step
  have l0lt : S.get (26, A, 0) < 2 ^ 256 := hW3 ▸ W_lt _ _
  generalize hl0 : S.get (26, A, 0) = l0 at hW3 l0lt
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m4, c4, rfl, hW4, hF4⟩
  simp only [Post.bind_ok']
  g0_norm hW4
  g0_norm hF4
  rw [hw, hW3] at hW4
  rw [hw] at hF4
  have hR4 : H.Rel m4 S := H.frame _ _ _ hR3 (fun x hx => hF4 x (by simp only [Own] at hx; omega))
  have hG4 := Ag.word hG3 (fun x _ hx => hF4 x hx) (by omega)
  have t4_1056 : W m4 (M.wb + 1056) = l0 := by rw [W_congr fun x h1 h2 => hF4 x (by omega), hW3]
  have z4 : W m4 M.wb = 0 := by rw [hG4.W (by n0_ag), z1]
  have p4 : W m4 (a.toNat) = A := by rw [hG4.W (by n0_ag), a01]
  try clear hW3
  try clear hF4
  try clear z3
  try clear p3
  try clear hR3
  try clear hG3
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR4 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m5, c5, rfl, hR5, hW5, hF5⟩
  g0_norm hW5
  g0_norm hF5
  simp only [Post.bind_ok']
  rw [hw, p4, z4] at hW5
  rw [hw] at hF5
  have hG5 := Ag.word hG4 hF5 (by omega)
  have t5_32 : W m5 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF5 x (by simp only [Own]; omega) (by omega), hW4]
  have z5 : W m5 M.wb = 0 := by rw [hG5.W (by n0_ag), z1]
  have p5 : W m5 (a.toNat) = A := by rw [hG5.W (by n0_ag), a01]
  try clear hW4
  try clear t4_1056
  try clear hF5
  try clear z4
  try clear p4
  try clear hR4
  try clear hG4
  repeat sx_step
  have l1lt : S.get (27, A, 0) < 2 ^ 256 := hW5 ▸ W_lt _ _
  generalize hl1 : S.get (27, A, 0) = l1 at hW5 l1lt
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m6, c6, rfl, hW6, hF6⟩
  simp only [Post.bind_ok']
  g0_norm hW6
  g0_norm hF6
  rw [hw, hW5] at hW6
  rw [hw] at hF6
  have hR6 : H.Rel m6 S := H.frame _ _ _ hR5 (fun x hx => hF6 x (by simp only [Own] at hx; omega))
  have hG6 := Ag.word hG5 (fun x _ hx => hF6 x hx) (by omega)
  have t6_32 : W m6 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF6 x (by omega), t5_32]
  have t6_1056 : W m6 (M.wb + 1056) = l1 := by rw [W_congr fun x h1 h2 => hF6 x (by omega), hW5]
  have z6 : W m6 M.wb = 0 := by rw [hG6.W (by n0_ag), z1]
  have p6 : W m6 (a.toNat) = A := by rw [hG6.W (by n0_ag), a01]
  try clear t5_32
  try clear hW5
  try clear hF6
  try clear z5
  try clear p5
  try clear hR5
  try clear hG5
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR6 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m7, c7, rfl, hR7, hW7, hF7⟩
  g0_norm hW7
  g0_norm hF7
  simp only [Post.bind_ok']
  rw [hw, z6] at hW7
  rw [hw] at hF7
  have hG7 := Ag.word hG6 hF7 (by omega)
  have t7_32 : W m7 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF7 x (by simp only [Own]; omega) (by omega), t6_32]
  have t7_64 : W m7 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF7 x (by simp only [Own]; omega) (by omega), hW6]
  have z7 : W m7 M.wb = 0 := by rw [hG7.W (by n0_ag), z1]
  have p7 : W m7 (a.toNat) = A := by rw [hG7.W (by n0_ag), a01]
  try clear t6_32
  try clear hW6
  try clear t6_1056
  try clear hF7
  try clear z6
  try clear p6
  try clear hR6
  try clear hG6
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m8, c8, rfl, hW8, hF8⟩
  simp only [Post.bind_ok']
  g0_norm hW8
  g0_norm hF8
  rw [hw] at hW8 hF8
  replace hW8 : W m8 (M.wb + 1088) = 1 := by rw [hW8]
  have hR8 : H.Rel m8 S := H.frame _ _ _ hR7 (fun x hx => hF8 x (by simp only [Own] at hx; omega))
  have hG8 := Ag.word hG7 (fun x _ hx => hF8 x hx) (by omega)
  have t8_32 : W m8 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF8 x (by omega), t7_32]
  have t8_64 : W m8 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF8 x (by omega), t7_64]
  have t8_1056 : W m8 (M.wb + 1056) = S.get (29, 0, 0) := by rw [W_congr fun x h1 h2 => hF8 x (by omega), hW7]
  have z8 : W m8 M.wb = 0 := by rw [hG8.W (by n0_ag), z1]
  have p8 : W m8 (a.toNat) = A := by rw [hG8.W (by n0_ag), a01]
  try clear t7_32
  try clear t7_64
  try clear hW7
  try clear hF8
  try clear z7
  try clear p7
  try clear hR7
  try clear hG7
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t8_1056, hW8]
  by_cases c2 : S.get (29, 0, 0) = 1
  case neg =>
    simp only [arith_cmp_eq, c2, ite_false, reduceCtorEq]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m9, c9, rfl, hW9, hF9⟩
    simp only [Post.bind_ok']
    g0_norm hW9
    g0_norm hF9
    rw [hw] at hW9 hF9
    replace hW9 : W m9 (M.wb + 1056) = 340282366920938463463374607431768211455 := by rw [hW9]
    have hR9 : H.Rel m9 S := H.frame _ _ _ hR8 (fun x hx => hF9 x (by simp only [Own] at hx; omega))
    have hG9 := Ag.word hG8 (fun x _ hx => hF9 x hx) (by omega)
    have t9_32 : W m9 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF9 x (by omega), t8_32]
    have t9_64 : W m9 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF9 x (by omega), t8_64]
    have t9_1088 : W m9 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF9 x (by omega), hW8]
    have z9 : W m9 M.wb = 0 := by rw [hG9.W (by n0_ag), z1]
    have p9 : W m9 (a.toNat) = A := by rw [hG9.W (by n0_ag), a01]
    try clear t8_32
    try clear t8_64
    try clear t8_1056
    try clear hW8
    try clear hF9
    try clear z8
    try clear p8
    try clear hR8
    try clear hG8
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, t9_64, hW9]
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455
    case neg =>
      simp only [cmpCode_ne_two, c4, ite_false]
      repeat sx_step
      refine ⟨1, m9, c9, rfl, rfl, ?_⟩
      rw [arith_pr_run, A0]
      simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, c1, c2, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
      first | exact hR9 | exact ⟨rfl, hR9⟩
    simp only [cmpCode_ne_two, c4, ite_true]
    repeat sx_step
    refine (H.put _ S _ _ _ _ hR9 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m10, c10, rfl, hR10, hF10⟩
    simp only [Post.bind_ok']
    g0_norm hR10
    rw [hw, z9, t9_64] at hR10
    repeat sx_step
    refine ⟨0, m10, c10, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, c1, c2, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR10 | exact ⟨rfl, hR10⟩
  simp only [arith_cmp_eq, c2, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR8 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m9, c9, rfl, hR9, hW9, hF9⟩
  g0_norm hW9
  g0_norm hF9
  simp only [Post.bind_ok']
  rw [hw, p8, z8] at hW9
  rw [hw] at hF9
  have hG9 := Ag.word hG8 hF9 (by omega)
  have t9_32 : W m9 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF9 x (by simp only [Own]; omega) (by omega), t8_32]
  have t9_64 : W m9 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF9 x (by simp only [Own]; omega) (by omega), t8_64]
  have t9_1088 : W m9 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF9 x (by simp only [Own]; omega) (by omega), hW8]
  have z9 : W m9 M.wb = 0 := by rw [hG9.W (by n0_ag), z1]
  have p9 : W m9 (a.toNat) = A := by rw [hG9.W (by n0_ag), a01]
  try clear t8_32
  try clear t8_64
  try clear t8_1056
  try clear hW8
  try clear hF9
  try clear z8
  try clear p8
  try clear hR8
  try clear hG8
  repeat sx_step
  have l2lt : S.get (5, A, 0) < 2 ^ 256 := hW9 ▸ W_lt _ _
  generalize hl2 : S.get (5, A, 0) = l2 at hW9 l2lt
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m10, c10, rfl, hW10, hF10⟩
  simp only [Post.bind_ok']
  g0_norm hW10
  g0_norm hF10
  rw [hw, hW9] at hW10
  rw [hw] at hF10
  have hR10 : H.Rel m10 S := H.frame _ _ _ hR9 (fun x hx => hF10 x (by simp only [Own] at hx; omega))
  have hG10 := Ag.word hG9 (fun x _ hx => hF10 x hx) (by omega)
  have t10_32 : W m10 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF10 x (by omega), t9_32]
  have t10_64 : W m10 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF10 x (by omega), t9_64]
  have t10_1056 : W m10 (M.wb + 1056) = l2 := by rw [W_congr fun x h1 h2 => hF10 x (by omega), hW9]
  have t10_1088 : W m10 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF10 x (by omega), t9_1088]
  have z10 : W m10 M.wb = 0 := by rw [hG10.W (by n0_ag), z1]
  have p10 : W m10 (a.toNat) = A := by rw [hG10.W (by n0_ag), a01]
  try clear t9_32
  try clear t9_64
  try clear hW9
  try clear t9_1088
  try clear hF10
  try clear z9
  try clear p9
  try clear hR9
  try clear hG9
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW10, z10]
  rw [cmpCode_zero]
  by_cases c3 : l2 = 0
  case pos =>
    simp only [c3, ite_true, not_true_eq_false, ite_false]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m11, c11, rfl, hW11, hF11⟩
    simp only [Post.bind_ok']
    g0_norm hW11
    g0_norm hF11
    rw [hw] at hW11 hF11
    replace hW11 : W m11 (M.wb + 1056) = 340282366920938463463374607431768211455 := by rw [hW11]
    have hR11 : H.Rel m11 S := H.frame _ _ _ hR10 (fun x hx => hF11 x (by simp only [Own] at hx; omega))
    have hG11 := Ag.word hG10 (fun x _ hx => hF11 x hx) (by omega)
    have t11_32 : W m11 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF11 x (by omega), t10_32]
    have t11_64 : W m11 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF11 x (by omega), t10_64]
    have t11_96 : W m11 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF11 x (by omega), hW10]
    have t11_1088 : W m11 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF11 x (by omega), t10_1088]
    have z11 : W m11 M.wb = 0 := by rw [hG11.W (by n0_ag), z1]
    have p11 : W m11 (a.toNat) = A := by rw [hG11.W (by n0_ag), a01]
    try clear t10_32
    try clear t10_64
    try clear hW10
    try clear t10_1056
    try clear t10_1088
    try clear hF11
    try clear z10
    try clear p10
    try clear hR10
    try clear hG10
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, t11_64, hW11]
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455
    case neg =>
      simp only [cmpCode_ne_two, c4, ite_false]
      repeat sx_step
      refine ⟨1, m11, c11, rfl, rfl, ?_⟩
      rw [arith_pr_run, A0]
      simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, c1, c2, c3, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
      first | exact hR11 | exact ⟨rfl, hR11⟩
    simp only [cmpCode_ne_two, c4, ite_true]
    repeat sx_step
    refine (H.put _ S _ _ _ _ hR11 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m12, c12, rfl, hR12, hF12⟩
    simp only [Post.bind_ok']
    g0_norm hR12
    rw [hw, z11, t11_64] at hR12
    repeat sx_step
    refine ⟨0, m12, c12, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, c1, c2, c3, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR12 | exact ⟨rfl, hR12⟩
  simp only [c3, ite_false, reduceCtorEq, not_false_eq_true, ite_true]
  repeat sx_step
  refine (H.get _ S _ _ _ _ hR10 ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m11, c11, rfl, hR11, hW11, hF11⟩
  g0_norm hW11
  g0_norm hF11
  simp only [Post.bind_ok']
  rw [hw, z10] at hW11
  rw [hw] at hF11
  have hG11 := Ag.word hG10 hF11 (by omega)
  have t11_32 : W m11 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), t10_32]
  have t11_64 : W m11 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), t10_64]
  have t11_96 : W m11 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), hW10]
  have t11_1088 : W m11 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF11 x (by simp only [Own]; omega) (by omega), t10_1088]
  have z11 : W m11 M.wb = 0 := by rw [hG11.W (by n0_ag), z1]
  have p11 : W m11 (a.toNat) = A := by rw [hG11.W (by n0_ag), a01]
  try clear t10_32
  try clear t10_64
  try clear hW10
  try clear t10_1056
  try clear t10_1088
  try clear hF11
  try clear z10
  try clear p10
  try clear hR10
  try clear hG10
  repeat sx_step
  have l3lt : S.get (10, 0, 0) < 2 ^ 256 := hW11 ▸ W_lt _ _
  generalize hl3 : S.get (10, 0, 0) = l3 at hW11 l3lt
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m12, c12, rfl, hW12, hF12⟩
  simp only [Post.bind_ok']
  g0_norm hW12
  g0_norm hF12
  rw [hw, hW11] at hW12
  rw [hw] at hF12
  have hR12 : H.Rel m12 S := H.frame _ _ _ hR11 (fun x hx => hF12 x (by simp only [Own] at hx; omega))
  have hG12 := Ag.word hG11 (fun x _ hx => hF12 x hx) (by omega)
  have t12_32 : W m12 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_32]
  have t12_64 : W m12 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_64]
  have t12_96 : W m12 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_96]
  have t12_1056 : W m12 (M.wb + 1056) = l3 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), hW11]
  have t12_1088 : W m12 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF12 x (by omega), t11_1088]
  have z12 : W m12 M.wb = 0 := by rw [hG12.W (by n0_ag), z1]
  have p12 : W m12 (a.toNat) = A := by rw [hG12.W (by n0_ag), a01]
  try clear t11_32
  try clear t11_64
  try clear t11_96
  try clear hW11
  try clear t11_1088
  try clear hF12
  try clear z11
  try clear p11
  try clear hR11
  try clear hG11
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW12, t12_32]
  by_cases c5 : l0 ≤ l3
  case neg =>
    simp only [cmpCode_ne_zero, c5, ite_false]
    repeat sx_step
    refine ⟨1, m12, c12, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, hl3, c1, c2, c3, c5, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR12 | exact ⟨rfl, hR12⟩
  simp only [cmpCode_ne_zero, c5, ite_true]
  repeat sx_step
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m13, c13, rfl, hW13, hF13⟩
  simp only [Post.bind_ok']
  g0_norm hW13
  g0_norm hF13
  g0_norm_goal
  rw [hw, hW12, t12_32] at hW13
  rw [hw] at hF13
  rw [hw, hW12, t12_32]
  have hc13 : ¬ (l3) < (l0) := by exact Nat.not_lt_of_le c5
  simp only [hc13, decide_false]
  rw [sub_mod_of_le (l3lt) (c5)] at hW13
  have hR13 : H.Rel m13 S := H.frame _ _ _ hR12 (fun x hx => hF13 x (by simp only [Own] at hx; omega))
  have hG13 := Ag.word hG12 (fun x _ hx => hF13 x hx) (by omega)
  have t13_32 : W m13 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_32]
  have t13_64 : W m13 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_64]
  have t13_96 : W m13 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_96]
  have t13_128 : W m13 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF13 x (by omega), hW12]
  have t13_1088 : W m13 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF13 x (by omega), t12_1088]
  have z13 : W m13 M.wb = 0 := by rw [hG13.W (by n0_ag), z1]
  have p13 : W m13 (a.toNat) = A := by rw [hG13.W (by n0_ag), a01]
  try clear t12_32
  try clear t12_64
  try clear t12_96
  try clear hW12
  try clear t12_1056
  try clear t12_1088
  try clear hF13
  try clear z12
  try clear p12
  try clear hR12
  try clear hG12
  repeat sx_step
  generalize hg_D : (l3) - (l0) = D at hW13
  have hh_D : arith_hide ((l3) - (l0) = D) := by unfold arith_hide; exact hg_D
  clear hg_D
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m14, c14, rfl, hW14, hF14⟩
  simp only [Post.bind_ok']
  g0_norm hW14
  g0_norm hF14
  rw [hw, hW13] at hW14
  rw [hw] at hF14
  have hR14 : H.Rel m14 S := H.frame _ _ _ hR13 (fun x hx => hF14 x (by simp only [Own] at hx; omega))
  have hG14 := Ag.word hG13 (fun x _ hx => hF14 x hx) (by omega)
  have t14_32 : W m14 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_32]
  have t14_64 : W m14 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_64]
  have t14_96 : W m14 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_96]
  have t14_128 : W m14 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_128]
  have t14_1056 : W m14 (M.wb + 1056) = D := by rw [W_congr fun x h1 h2 => hF14 x (by omega), hW13]
  have t14_1088 : W m14 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF14 x (by omega), t13_1088]
  have z14 : W m14 M.wb = 0 := by rw [hG14.W (by n0_ag), z1]
  have p14 : W m14 (a.toNat) = A := by rw [hG14.W (by n0_ag), a01]
  try clear t13_32
  try clear t13_64
  try clear t13_96
  try clear t13_128
  try clear hW13
  try clear t13_1088
  try clear hF14
  try clear z13
  try clear p13
  try clear hR13
  try clear hG13
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m15, c15, rfl, hW15, hF15⟩
  simp only [Post.bind_ok']
  g0_norm hW15
  g0_norm hF15
  rw [hw] at hW15 hF15
  replace hW15 : W m15 (M.wb + 1056) = 1 := by rw [hW15]
  have hR15 : H.Rel m15 S := H.frame _ _ _ hR14 (fun x hx => hF15 x (by simp only [Own] at hx; omega))
  have hG15 := Ag.word hG14 (fun x _ hx => hF15 x hx) (by omega)
  have t15_32 : W m15 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_32]
  have t15_64 : W m15 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_64]
  have t15_96 : W m15 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_96]
  have t15_128 : W m15 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_128]
  have t15_160 : W m15 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF15 x (by omega), hW14]
  have t15_1088 : W m15 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF15 x (by omega), t14_1088]
  have z15 : W m15 M.wb = 0 := by rw [hG15.W (by n0_ag), z1]
  have p15 : W m15 (a.toNat) = A := by rw [hG15.W (by n0_ag), a01]
  try clear t14_32
  try clear t14_64
  try clear t14_96
  try clear t14_128
  try clear hW14
  try clear t14_1056
  try clear t14_1088
  try clear hF15
  try clear z14
  try clear p14
  try clear hR14
  try clear hG14
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t15_160, hW15]
  by_cases c6 : 1 ≤ D
  case neg =>
    simp only [cmpCode_ne_zero, c6, ite_false]
    repeat sx_step
    refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, m16, c16, rfl, hW16, hF16⟩
    simp only [Post.bind_ok']
    g0_norm hW16
    g0_norm hF16
    rw [hw] at hW16 hF16
    replace hW16 : W m16 (M.wb + 1056) = 340282366920938463463374607431768211455 := by rw [hW16]
    have hR16 : H.Rel m16 S := H.frame _ _ _ hR15 (fun x hx => hF16 x (by simp only [Own] at hx; omega))
    have hG16 := Ag.word hG15 (fun x _ hx => hF16 x hx) (by omega)
    have t16_32 : W m16 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_32]
    have t16_64 : W m16 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_64]
    have t16_96 : W m16 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_96]
    have t16_128 : W m16 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_128]
    have t16_160 : W m16 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_160]
    have t16_1088 : W m16 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1088]
    have z16 : W m16 M.wb = 0 := by rw [hG16.W (by n0_ag), z1]
    have p16 : W m16 (a.toNat) = A := by rw [hG16.W (by n0_ag), a01]
    try clear t15_32
    try clear t15_64
    try clear t15_96
    try clear t15_128
    try clear t15_160
    try clear hW15
    try clear t15_1088
    try clear hF16
    try clear z15
    try clear p15
    try clear hR15
    try clear hG15
    repeat sx_step
    refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
    · n0_side
    · n0_side
    · n0_side
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
    g0_norm_goal
    rw [hw, t16_64, hW16]
    by_cases c4 : l1 ≤ 340282366920938463463374607431768211455
    case neg =>
      simp only [cmpCode_ne_two, c4, ite_false]
      repeat sx_step
      refine ⟨1, m16, c16, rfl, rfl, ?_⟩
      rw [arith_pr_run, A0]
      have e_D := hh_D
      unfold arith_hide at e_D
      subst e_D
      simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, hl3, c1, c2, c3, c5, c6, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
      first | exact hR16 | exact ⟨rfl, hR16⟩
    simp only [cmpCode_ne_two, c4, ite_true]
    repeat sx_step
    refine (H.put _ S _ _ _ _ hR16 ?_).mono ?_
    · n0_side
    rintro o τ ⟨⟨r, rfl⟩, m17, c17, rfl, hR17, hF17⟩
    simp only [Post.bind_ok']
    g0_norm hR17
    rw [hw, z16, t16_64] at hR17
    repeat sx_step
    refine ⟨0, m17, c17, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    have e_D := hh_D
    unfold arith_hide at e_D
    subst e_D
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, hl3, c1, c2, c3, c5, c6, c4, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR17 | exact ⟨rfl, hR17⟩
  simp only [cmpCode_ne_zero, c6, ite_true]
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m16, c16, rfl, hW16, hF16⟩
  simp only [Post.bind_ok']
  g0_norm hW16
  g0_norm hF16
  rw [hw] at hW16 hF16
  replace hW16 : W m16 (M.wb + 1056) = 115792089237316195423570985008687907853269984665640564039457584007913129639935 := by rw [hW16]
  have hR16 : H.Rel m16 S := H.frame _ _ _ hR15 (fun x hx => hF16 x (by simp only [Own] at hx; omega))
  have hG16 := Ag.word hG15 (fun x _ hx => hF16 x hx) (by omega)
  have t16_32 : W m16 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_32]
  have t16_64 : W m16 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_64]
  have t16_96 : W m16 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_96]
  have t16_128 : W m16 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_128]
  have t16_160 : W m16 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_160]
  have t16_1088 : W m16 (M.wb + 1088) = 1 := by rw [W_congr fun x h1 h2 => hF16 x (by omega), t15_1088]
  have z16 : W m16 M.wb = 0 := by rw [hG16.W (by n0_ag), z1]
  have p16 : W m16 (a.toNat) = A := by rw [hG16.W (by n0_ag), a01]
  try clear t15_32
  try clear t15_64
  try clear t15_96
  try clear t15_128
  try clear t15_160
  try clear hW15
  try clear t15_1088
  try clear hF16
  try clear z15
  try clear p15
  try clear hR15
  try clear hG15
  repeat sx_step
  refine (lr_iszero_spec M.iszero _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t16_160]
  simp only [show ¬ (D = 0) from Nat.pos_iff_ne_zero.mp c6, decide_false]
  repeat sx_step
  refine (H.div _ S _ _ _ hR16 ?_ ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · g0_norm_goal; rw [hw, t16_160]; exact Nat.pos_iff_ne_zero.mp c6
  · n0_side
  rintro o τ ⟨rfl, m17, c17, rfl, hR17, hF17, hW17⟩
  simp only [Post.bind_ok']
  g0_norm hW17
  g0_norm hF17
  rw [hw, hW16, t16_160] at hW17
  rw [hw] at hF17
  have hG17 := Ag.word hG16 hF17 (by omega)
  have t17_32 : W m17 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF17 x (by simp only [Own]; omega) (by omega), t16_32]
  have t17_64 : W m17 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF17 x (by simp only [Own]; omega) (by omega), t16_64]
  have t17_96 : W m17 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF17 x (by simp only [Own]; omega) (by omega), t16_96]
  have t17_128 : W m17 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF17 x (by simp only [Own]; omega) (by omega), t16_128]
  have t17_160 : W m17 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF17 x (by simp only [Own]; omega) (by omega), t16_160]
  have t17_1056 : W m17 (M.wb + 1056) = 115792089237316195423570985008687907853269984665640564039457584007913129639935 := by rw [W_congr fun x h1 h2 => hF17 x (by simp only [Own]; omega) (by omega), hW16]
  have z17 : W m17 M.wb = 0 := by rw [hG17.W (by n0_ag), z1]
  have p17 : W m17 (a.toNat) = A := by rw [hG17.W (by n0_ag), a01]
  try clear t16_32
  try clear t16_64
  try clear t16_96
  try clear t16_128
  try clear t16_160
  try clear hW16
  try clear t16_1088
  try clear hF17
  try clear z16
  try clear p16
  try clear hR16
  try clear hG16
  repeat sx_step
  have hqd : (115792089237316195423570985008687907853269984665640564039457584007913129639935) / (D) * D ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 := Nat.div_mul_le_self _ _
  generalize hg_Qd : (115792089237316195423570985008687907853269984665640564039457584007913129639935) / (D) = Qd at hW17 hqd
  have hh_Qd : arith_hide ((115792089237316195423570985008687907853269984665640564039457584007913129639935) / (D) = Qd) := by unfold arith_hide; exact hg_Qd
  clear hg_Qd
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t17_96, hW17]
  by_cases c7 : l2 ≤ Qd
  case neg =>
    simp only [cmpCode_ne_two, c7, ite_false]
    repeat sx_step
    refine ⟨1, m17, c17, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    have e_Qd := hh_Qd
    unfold arith_hide at e_Qd
    subst e_Qd
    have e_D := hh_D
    unfold arith_hide at e_D
    subst e_D
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, hl3, c1, c2, c3, c5, c6, c7, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR17 | exact ⟨rfl, hR17⟩
  simp only [cmpCode_ne_two, c7, ite_true]
  repeat sx_step
  have hm : l2 * D ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 := Nat.le_trans (Nat.mul_le_mul_right D c7) hqd
  refine (H.mul _ S _ _ _ hR17 ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨m18, c18, rfl, hR18, hF18, hM18⟩
  g0_norm hF18
  g0_norm hM18
  rw [hw, t17_96, t17_160] at hM18
  rw [hw] at hF18
  rcases hM18 with ⟨hml18, rfl, hW18⟩ | ⟨hov18, rfl⟩
  case inr =>
    exfalso
    exact absurd hov18 (Nat.not_le.mpr (Nat.lt_of_le_of_lt hm (by decide)))
  simp only [Post.bind_ok']
  have hG18 := Ag.word hG17 hF18 (by omega)
  have t18_32 : W m18 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_32]
  have t18_64 : W m18 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_64]
  have t18_96 : W m18 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_96]
  have t18_128 : W m18 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_128]
  have t18_160 : W m18 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), t17_160]
  have t18_1088 : W m18 (M.wb + 1088) = Qd := by rw [W_congr fun x h1 h2 => hF18 x (by simp only [Own]; omega) (by omega), hW17]
  have z18 : W m18 M.wb = 0 := by rw [hG18.W (by n0_ag), z1]
  have p18 : W m18 (a.toNat) = A := by rw [hG18.W (by n0_ag), a01]
  try clear t17_32
  try clear t17_64
  try clear t17_96
  try clear t17_128
  try clear t17_160
  try clear t17_1056
  try clear hW17
  try clear hF18
  try clear z17
  try clear p17
  try clear hR17
  try clear hG17
  repeat sx_step
  generalize hg_Pm : (l2) * (D) = Pm at hW18 hm
  have hh_Pm : arith_hide ((l2) * (D) = Pm) := by unfold arith_hide; exact hg_Pm
  clear hg_Pm
  refine (H.divc _ S _ _ _ hR18 ?_ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · decide
  · n0_side
  rintro o τ ⟨rfl, m19, c19, rfl, hR19, hF19, hW19⟩
  simp only [Post.bind_ok']
  g0_norm hW19
  g0_norm hF19
  rw [hw, hW18] at hW19
  rw [hw] at hF19
  have hG19 := Ag.word hG18 hF19 (by omega)
  have t19_32 : W m19 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF19 x (by simp only [Own]; omega) (by omega), t18_32]
  have t19_64 : W m19 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF19 x (by simp only [Own]; omega) (by omega), t18_64]
  have t19_96 : W m19 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF19 x (by simp only [Own]; omega) (by omega), t18_96]
  have t19_128 : W m19 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF19 x (by simp only [Own]; omega) (by omega), t18_128]
  have t19_160 : W m19 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF19 x (by simp only [Own]; omega) (by omega), t18_160]
  have t19_1056 : W m19 (M.wb + 1056) = Pm := by rw [W_congr fun x h1 h2 => hF19 x (by simp only [Own]; omega) (by omega), hW18]
  have z19 : W m19 M.wb = 0 := by rw [hG19.W (by n0_ag), z1]
  have p19 : W m19 (a.toNat) = A := by rw [hG19.W (by n0_ag), a01]
  try clear t18_32
  try clear t18_64
  try clear t18_96
  try clear t18_128
  try clear t18_160
  try clear hW18
  try clear t18_1088
  try clear hF19
  try clear z18
  try clear p18
  try clear hR18
  try clear hG18
  repeat sx_step
  have hL5 : (Pm) / 1000000000000000000 ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 := Nat.le_trans (Nat.div_le_self _ _) hm
  generalize hg_L5 : (Pm) / 1000000000000000000 = L5 at hW19 hL5
  have hh_L5 : arith_hide ((Pm) / 1000000000000000000 = L5) := by unfold arith_hide; exact hg_L5
  clear hg_L5
  refine (lr_copy_spec M.copy M.set _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m20, c20, rfl, hW20, hF20⟩
  simp only [Post.bind_ok']
  g0_norm hW20
  g0_norm hF20
  rw [hw, hW19] at hW20
  rw [hw] at hF20
  have hR20 : H.Rel m20 S := H.frame _ _ _ hR19 (fun x hx => hF20 x (by simp only [Own] at hx; omega))
  have hG20 := Ag.word hG19 (fun x _ hx => hF20 x hx) (by omega)
  have t20_32 : W m20 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF20 x (by omega), t19_32]
  have t20_64 : W m20 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF20 x (by omega), t19_64]
  have t20_96 : W m20 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF20 x (by omega), t19_96]
  have t20_128 : W m20 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF20 x (by omega), t19_128]
  have t20_160 : W m20 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF20 x (by omega), t19_160]
  have t20_1056 : W m20 (M.wb + 1056) = Pm := by rw [W_congr fun x h1 h2 => hF20 x (by omega), t19_1056]
  have t20_1088 : W m20 (M.wb + 1088) = L5 := by rw [W_congr fun x h1 h2 => hF20 x (by omega), hW19]
  have z20 : W m20 M.wb = 0 := by rw [hG20.W (by n0_ag), z1]
  have p20 : W m20 (a.toNat) = A := by rw [hG20.W (by n0_ag), a01]
  try clear t19_32
  try clear t19_64
  try clear t19_96
  try clear t19_128
  try clear t19_160
  try clear t19_1056
  try clear hW19
  try clear hF20
  try clear z19
  try clear p19
  try clear hR19
  try clear hG19
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m21, c21, rfl, hW21, hF21⟩
  simp only [Post.bind_ok']
  g0_norm hW21
  g0_norm hF21
  rw [hw] at hW21 hF21
  replace hW21 : W m21 (M.wb + 1056) = 115792089237316195423570985008687907853269984665640564039457584007913129639935 := by rw [hW21]
  have hR21 : H.Rel m21 S := H.frame _ _ _ hR20 (fun x hx => hF21 x (by simp only [Own] at hx; omega))
  have hG21 := Ag.word hG20 (fun x _ hx => hF21 x hx) (by omega)
  have t21_32 : W m21 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_32]
  have t21_64 : W m21 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_64]
  have t21_96 : W m21 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_96]
  have t21_128 : W m21 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_128]
  have t21_160 : W m21 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_160]
  have t21_192 : W m21 (M.wb + 192) = L5 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), hW20]
  have t21_1088 : W m21 (M.wb + 1088) = L5 := by rw [W_congr fun x h1 h2 => hF21 x (by omega), t20_1088]
  have z21 : W m21 M.wb = 0 := by rw [hG21.W (by n0_ag), z1]
  have p21 : W m21 (a.toNat) = A := by rw [hG21.W (by n0_ag), a01]
  try clear t20_32
  try clear t20_64
  try clear t20_96
  try clear t20_128
  try clear t20_160
  try clear hW20
  try clear t20_1056
  try clear t20_1088
  try clear hF21
  try clear z20
  try clear p20
  try clear hR20
  try clear hG20
  repeat sx_step
  refine (lr_sub_spec M.sub M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m22, c22, rfl, hW22, hF22⟩
  simp only [Post.bind_ok']
  g0_norm hW22
  g0_norm hF22
  g0_norm_goal
  rw [hw, hW21, t21_192] at hW22
  rw [hw] at hF22
  rw [hw, hW21, t21_192]
  have hc22 : ¬ (115792089237316195423570985008687907853269984665640564039457584007913129639935) < (L5) := by exact Nat.not_lt_of_le hL5
  simp only [hc22, decide_false]
  rw [sub_mod_of_le (show 115792089237316195423570985008687907853269984665640564039457584007913129639935 < 2 ^ 256 by decide) (hL5)] at hW22
  have hR22 : H.Rel m22 S := H.frame _ _ _ hR21 (fun x hx => hF22 x (by simp only [Own] at hx; omega))
  have hG22 := Ag.word hG21 (fun x _ hx => hF22 x hx) (by omega)
  have t22_32 : W m22 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_32]
  have t22_64 : W m22 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_64]
  have t22_96 : W m22 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_96]
  have t22_128 : W m22 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_128]
  have t22_160 : W m22 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_160]
  have t22_192 : W m22 (M.wb + 192) = L5 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), t21_192]
  have t22_1056 : W m22 (M.wb + 1056) = 115792089237316195423570985008687907853269984665640564039457584007913129639935 := by rw [W_congr fun x h1 h2 => hF22 x (by omega), hW21]
  have z22 : W m22 M.wb = 0 := by rw [hG22.W (by n0_ag), z1]
  have p22 : W m22 (a.toNat) = A := by rw [hG22.W (by n0_ag), a01]
  try clear t21_32
  try clear t21_64
  try clear t21_96
  try clear t21_128
  try clear t21_160
  try clear t21_192
  try clear hW21
  try clear t21_1088
  try clear hF22
  try clear z21
  try clear p21
  try clear hR21
  try clear hG21
  repeat sx_step
  have hS0 : L5 ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 := hL5
  generalize hg_Rm : (115792089237316195423570985008687907853269984665640564039457584007913129639935) - (L5) = Rm at hW22
  have hh_Rm : arith_hide ((115792089237316195423570985008687907853269984665640564039457584007913129639935) - (L5) = Rm) := by unfold arith_hide; exact hg_Rm
  clear hg_Rm
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t22_64, hW22]
  by_cases c8 : l1 ≤ Rm
  case neg =>
    simp only [cmpCode_ne_two, c8, ite_false]
    repeat sx_step
    refine ⟨1, m22, c22, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    have e_Rm := hh_Rm
    unfold arith_hide at e_Rm
    subst e_Rm
    have e_L5 := hh_L5
    unfold arith_hide at e_L5
    subst e_L5
    have e_Pm := hh_Pm
    unfold arith_hide at e_Pm
    subst e_Pm
    have e_Qd := hh_Qd
    unfold arith_hide at e_Qd
    subst e_Qd
    have e_D := hh_D
    unfold arith_hide at e_D
    subst e_D
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, hl3, c1, c2, c3, c5, c6, c7, c8, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR22 | exact ⟨rfl, hR22⟩
  simp only [cmpCode_ne_two, c8, ite_true]
  repeat sx_step
  have hS : l1 + L5 ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 := by
    have e := hh_Rm
    unfold arith_hide at e
    exact Nat.add_le_of_le_sub hL5 (e ▸ c8)
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m23, c23, rfl, hW23, hF23⟩
  simp only [Post.bind_ok']
  g0_norm hW23
  g0_norm hF23
  g0_norm_goal
  rw [hw, t22_64, t22_192] at hW23
  rw [hw] at hF23
  rw [hw, t22_64, t22_192]
  have hc23 : ¬ 2 ^ 256 ≤ (l1) + (L5) := by exact Nat.not_le.mpr (Nat.lt_of_le_of_lt hS (by decide))
  simp only [hc23, decide_false]
  rw [Nat.mod_eq_of_lt (Nat.lt_of_not_le hc23)] at hW23
  have hR23 : H.Rel m23 S := H.frame _ _ _ hR22 (fun x hx => hF23 x (by simp only [Own] at hx; omega))
  have hG23 := Ag.word hG22 (fun x _ hx => hF23 x hx) (by omega)
  have t23_32 : W m23 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_32]
  have t23_64 : W m23 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_64]
  have t23_96 : W m23 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_96]
  have t23_128 : W m23 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_128]
  have t23_160 : W m23 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_160]
  have t23_192 : W m23 (M.wb + 192) = L5 := by rw [W_congr fun x h1 h2 => hF23 x (by omega), t22_192]
  have t23_1088 : W m23 (M.wb + 1088) = Rm := by rw [W_congr fun x h1 h2 => hF23 x (by omega), hW22]
  have z23 : W m23 M.wb = 0 := by rw [hG23.W (by n0_ag), z1]
  have p23 : W m23 (a.toNat) = A := by rw [hG23.W (by n0_ag), a01]
  try clear t22_32
  try clear t22_64
  try clear t22_96
  try clear t22_128
  try clear t22_160
  try clear t22_192
  try clear t22_1056
  try clear hW22
  try clear hF23
  try clear z22
  try clear p22
  try clear hR22
  try clear hG22
  repeat sx_step
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m24, c24, rfl, hW24, hF24⟩
  simp only [Post.bind_ok']
  g0_norm hW24
  g0_norm hF24
  rw [hw] at hW24 hF24
  replace hW24 : W m24 (M.wb + 1088) = 340282366920938463463374607431768211455 := by rw [hW24]
  have hR24 : H.Rel m24 S := H.frame _ _ _ hR23 (fun x hx => hF24 x (by simp only [Own] at hx; omega))
  have hG24 := Ag.word hG23 (fun x _ hx => hF24 x hx) (by omega)
  have t24_32 : W m24 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_32]
  have t24_64 : W m24 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_64]
  have t24_96 : W m24 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_96]
  have t24_128 : W m24 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_128]
  have t24_160 : W m24 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_160]
  have t24_192 : W m24 (M.wb + 192) = L5 := by rw [W_congr fun x h1 h2 => hF24 x (by omega), t23_192]
  have t24_1056 : W m24 (M.wb + 1056) = (l1) + (L5) := by rw [W_congr fun x h1 h2 => hF24 x (by omega), hW23]
  have z24 : W m24 M.wb = 0 := by rw [hG24.W (by n0_ag), z1]
  have p24 : W m24 (a.toNat) = A := by rw [hG24.W (by n0_ag), a01]
  try clear t23_32
  try clear t23_64
  try clear t23_96
  try clear t23_128
  try clear t23_160
  try clear t23_192
  try clear hW23
  try clear t23_1088
  try clear hF24
  try clear z23
  try clear p23
  try clear hR23
  try clear hG23
  repeat sx_step
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, t24_1056, hW24]
  by_cases c9 : l1 + L5 ≤ 340282366920938463463374607431768211455
  case neg =>
    simp only [cmpCode_ne_two, c9, ite_false]
    repeat sx_step
    refine ⟨1, m24, c24, rfl, rfl, ?_⟩
    rw [arith_pr_run, A0]
    have e_Rm := hh_Rm
    unfold arith_hide at e_Rm
    subst e_Rm
    have e_L5 := hh_L5
    unfold arith_hide at e_L5
    subst e_L5
    have e_Pm := hh_Pm
    unfold arith_hide at e_Pm
    subst e_Pm
    have e_Qd := hh_Qd
    unfold arith_hide at e_Qd
    subst e_Qd
    have e_D := hh_D
    unfold arith_hide at e_D
    subst e_D
    simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, hl3, c1, c2, c3, c5, c6, c7, c8, c9, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
    first | exact hR24 | exact ⟨rfl, hR24⟩
  simp only [cmpCode_ne_two, c9, ite_true]
  repeat sx_step
  refine (lr_add_spec M.add M.set _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · n0_side
  · n0_side
  · n0_side
  · n0_side
  rintro o τ ⟨rfl, m25, c25, rfl, hW25, hF25⟩
  simp only [Post.bind_ok']
  g0_norm hW25
  g0_norm hF25
  g0_norm_goal
  rw [hw, t24_64, t24_192] at hW25
  rw [hw] at hF25
  rw [hw, t24_64, t24_192]
  have hc25 : ¬ 2 ^ 256 ≤ (l1) + (L5) := by exact Nat.not_le.mpr (Nat.lt_of_le_of_lt hS (by decide))
  simp only [hc25, decide_false]
  rw [Nat.mod_eq_of_lt (Nat.lt_of_not_le hc25)] at hW25
  have hR25 : H.Rel m25 S := H.frame _ _ _ hR24 (fun x hx => hF25 x (by simp only [Own] at hx; omega))
  have hG25 := Ag.word hG24 (fun x _ hx => hF25 x hx) (by omega)
  have t25_32 : W m25 (M.wb + 32) = l0 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_32]
  have t25_64 : W m25 (M.wb + 64) = l1 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_64]
  have t25_96 : W m25 (M.wb + 96) = l2 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_96]
  have t25_128 : W m25 (M.wb + 128) = l3 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_128]
  have t25_160 : W m25 (M.wb + 160) = D := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_160]
  have t25_192 : W m25 (M.wb + 192) = L5 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), t24_192]
  have t25_1088 : W m25 (M.wb + 1088) = 340282366920938463463374607431768211455 := by rw [W_congr fun x h1 h2 => hF25 x (by omega), hW24]
  have z25 : W m25 M.wb = 0 := by rw [hG25.W (by n0_ag), z1]
  have p25 : W m25 (a.toNat) = A := by rw [hG25.W (by n0_ag), a01]
  try clear t24_32
  try clear t24_64
  try clear t24_96
  try clear t24_128
  try clear t24_160
  try clear t24_192
  try clear t24_1056
  try clear hW24
  try clear hF25
  try clear z24
  try clear p24
  try clear hR24
  try clear hG24
  repeat sx_step
  refine (H.put _ S _ _ _ _ hR25 ?_).mono ?_
  · n0_side
  rintro o τ ⟨⟨r, rfl⟩, m26, c26, rfl, hR26, hF26⟩
  simp only [Post.bind_ok']
  g0_norm hR26
  rw [hw, z25, hW25] at hR26
  repeat sx_step
  refine ⟨0, m26, c26, rfl, rfl, ?_⟩
  rw [arith_pr_run, A0]
  have e_Rm := hh_Rm
  unfold arith_hide at e_Rm
  subst e_Rm
  have e_L5 := hh_L5
  unfold arith_hide at e_L5
  subst e_L5
  have e_Pm := hh_Pm
  unfold arith_hide at e_Pm
  subst e_Pm
  have e_Qd := hh_Qd
  unfold arith_hide at e_Qd
  subst e_Qd
  have e_D := hh_D
  unfold arith_hide at e_D
  subst e_D
  simp only [arith_prL, Nat.reducePow, Nat.reduceSub, hl0, hl1, hl2, hl3, c1, c2, c3, c5, c6, c7, c8, c9, ite_true, ite_false, ne_eq, not_false_eq_true, not_true_eq_false, and_self, and_true, true_and, and_false, false_and, Matches, errCode]
  first | exact hR26 | exact ⟨rfl, hR26⟩

end Gen0.T20N

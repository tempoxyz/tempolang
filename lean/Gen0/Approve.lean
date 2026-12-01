/-
  gen0's tlg_tip20_core_approve and tlg_tip20_core_set_supply_cap refine
  tip20_core.tl's approve and set_supply_cap. ModC is the whole module: Mod
  with the last two ops and the dispatcher tlg_tip20_core_call (Gen0/Call.lean).
-/
import Gen0.Mint

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

/-- gen0's whole tip20_core module in E: Mod, approve, set_supply_cap and the dispatcher. -/
structure ModC (E : Env) extends Mod E where
  approve : E.fn? "tlg_tip20_core_approve" = some g0_tlg_tip20_core_approve
  setSupplyCap : E.fn? "tlg_tip20_core_set_supply_cap" = some g0_tlg_tip20_core_set_supply_cap
  call : E.fn? "tlg_tip20_core_call" = some g0_tlg_tip20_core_call

/-- 2^128 - 1, the largest u128. -/
def U128MAX : Nat := 2 ^ 128 - 1

def approveL (S : Ledger.Store) (o sp v : Nat) : Ledger.Outcome × Ledger.Store := (.ok, S.set (1, o, sp) v)

def setSupplyCapL (S : Ledger.Store) (cap : Nat) : Ledger.Outcome × Ledger.Store :=
  if ¬ S.get (2, 0, 0) ≤ cap then (.stop (.revert "InvalidSupplyCap"), S)
  else if ¬ cap ≤ U128MAX then (.stop (.revert "SupplyCapExceeded"), S)
  else (.ok, S.set (3, 0, 0) cap)

section
open Ledger Ledger.Specs

/-- tip20_core.tl's approve, as Ledger.Specs.tip20_core has it. -/
def opApprove : Op :=
  { name := "approve",
    params := [{ name := "owner", ty := 0, role := 0 },
               { name := "spender", ty := 0, role := 0 },
               { name := "amount", ty := 1, role := 0 }],
    body := [Ledger.Stmt.assign 1 (Ledger.Expr.arg 0) (Ledger.Expr.arg 1) (Ledger.AOp.set) (Ledger.Expr.arg 2)] }

theorem opApprove_eq : tip20_core.op? "approve" = some opApprove := rfl

/-- tip20_core.tl's set_supply_cap, as Ledger.Specs.tip20_core has it. -/
def opSetSupplyCap : Op :=
  { name := "set_supply_cap",
    params := [{ name := "cap", ty := 1, role := 0 }],
    body := [Ledger.Stmt.require
               [{ op := Ledger.Cmp.ge,
                  l := Ledger.Expr.arg 0,
                  r := Ledger.Expr.cell 2 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0) }]
               "InvalidSupplyCap",
             Ledger.Stmt.require
               [{ op := Ledger.Cmp.le,
                  l := Ledger.Expr.arg 0,
                  r := Ledger.Expr.lit 340282366920938463463374607431768211455 }]
               "SupplyCapExceeded",
             Ledger.Stmt.assign 3 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0) (Ledger.AOp.set) (Ledger.Expr.arg 0)] }

theorem opSetSupplyCap_eq : tip20_core.op? "set_supply_cap" = some opSetSupplyCap := rfl

theorem approve_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Store) :
    runOp tip20_core opApprove args arrs S = approveL S (args 0) (args 1) (args 2) := by
  simp only [runOp, opApprove, execB, execS, evalCond, Ctx.eval, evalE, assignStep, AOp.apply, Cmp.holds,
    u128_tip20_core, approveL, W256, bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]

theorem set_supply_cap_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Store) :
    runOp tip20_core opSetSupplyCap args arrs S = setSupplyCapL S (args 0) := by
  simp only [runOp, opSetSupplyCap, execB, execS, evalCond, Ctx.eval, evalE, assignStep, AOp.apply, Cmp.holds,
    u128_tip20_core, setSupplyCapL, W256, U128MAX, bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]
  by_cases h1 : S.get (2, 0, 0) ≤ args 0 <;> by_cases h2 : args 0 ≤ 340282366920938463463374607431768211455 <;>
    ledger_close

end

/-- lr_cmp(x, y) != 0 is y <= x. -/
theorem cmpCode_ne_zero (x y : Nat) : cmpCode x y ≠ 0#64 ↔ y ≤ x := by
  unfold cmpCode
  by_cases h1 : x < y
  · simp [h1] <;> omega
  · by_cases h2 : x = y
    · simp [h2]
    · simp [h1, h2] <;> omega

theorem lr_set_u128max {m : Mem} {p : Nat}
    (h : W m p = (18446744073709551615#64 : Word).toNat + 2 ^ 64 * (18446744073709551615#64 : Word).toNat +
      2 ^ 128 * (0#64 : Word).toNat + 2 ^ 192 * (0#64 : Word).toNat) :
    W m p = U128MAX := by rw [h]; rfl

theorem approve_refines {E : Env} (M : ModC E) {a : Word} (H : Host E (Own M.wb a.toNat 96)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat) (ha : InData E a.toNat 96)
    (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_approve" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_core opApprove (argv σ.mem a.toNat) arrs S)) := by
  rw [approve_run]
  obtain ⟨ha1, ha2, ha3⟩ := ha
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  have A1 : argv σ.mem a.toNat 1 = W σ.mem (a.toNat + 32) := by simp [argv]
  have A2 : argv σ.mem a.toNat 2 = W σ.mem (a.toNat + 64) := by simp [argv]
  rw [A0, A1, A2]
  apply sx_call M.approve rfl (by omega)
  simp only [g0_tlg_tip20_core_approve]
  apply sx_decl_call'; sx_red
  refine (ws_spec M.toMod _ (by dsimp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  -- put(allowance, a, a + 32, a + 64)
  refine (H.put _ S _ _ _ _ ?_ ?_).mono ?_
  · exact hR
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m1, c1, rfl, hR1, hF1⟩
  simp only [Post.bind_ok']
  g0_norm hR1
  repeat sx_step
  exact ⟨0, m1, c1, rfl, rfl, by simp [Matches, approveL, hR1]⟩

theorem set_supply_cap_refines {E : Env} (M : ModC E) {a : Word} (H : Host E (Own M.wb a.toNat 32)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 32) (hdisj : a.toNat + 32 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_core_set_supply_cap" [a]) σ
      (OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_core opSetSupplyCap (argv σ.mem a.toNat) arrs S)) := by
  rw [set_supply_cap_run]
  have hw := M.w_toNat
  have hwd : InData E M.wb 1152 := M.data
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  have A0 : argv σ.mem a.toNat 0 = W σ.mem a.toNat := by simp [argv]
  rw [A0]
  generalize hC : W σ.mem a.toNat = C
  have hA0 := Ag.refl (Own M.wb a.toNat 32) M.wb σ.mem
  apply sx_call M.setSupplyCap rfl (by omega)
  simp only [g0_tlg_tip20_core_set_supply_cap]
  apply sx_decl_call'; sx_red
  refine (ws_spec M.toMod _ (by dsimp only [State.enter]; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  -- get(w + 1056, total_supply, w, w)
  refine (H.get _ S _ _ _ _ ?_ ?_ ?_ ?_).mono ?_
  · exact hR
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m1, c1, rfl, hR1, hW1, hF1⟩
  g0_norm hW1
  simp only [Post.bind_ok']
  have hA1 := Ag.word hA0 hF1 (by g0_side)
  rw [hw, hz] at hW1
  have z1 : W m1 M.wb = 0 := by rw [hA1.W (by g0_ag), hz]
  have c1' : W m1 a.toNat = C := by rw [hA1.W (by g0_ag), hC]
  repeat sx_step
  -- lr_cmp(a, w + 1056) != 0: the cap is at least the supply
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW1, c1']
  by_cases h1 : S.get (2, 0, 0) ≤ C
  case neg =>
    simp only [cmpCode_ne_zero, h1, ite_false]
    repeat sx_step
    exact ⟨6, m1, c1, rfl, rfl, by simp [Matches, setSupplyCapL, h1, errCode, hR1]⟩
  simp only [cmpCode_ne_zero, h1, ite_true]
  repeat sx_step
  -- lr_set(w + 1056, 2^128 - 1)
  refine (lr_set_word M.set _ _ _ _ _ _ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, m2, c2, rfl, hW2, hF2⟩
  simp only [Post.bind_ok']
  g0_norm hW2
  g0_norm hF2
  rw [hw] at hW2 hF2
  have hW2' := lr_set_u128max hW2
  have hA2 := Ag.word hA1 (fun x _ hx => hF2 x hx) (by omega)
  have hR2 : H.Rel m2 S := H.frame _ _ _ hR1 (fun x hx => hF2 x (by simp only [Own] at hx; omega))
  have z2 : W m2 M.wb = 0 := by rw [hA2.W (by g0_ag), hz]
  have c2' : W m2 a.toNat = C := by rw [hA2.W (by g0_ag), hC]
  repeat sx_step
  -- lr_cmp(a, w + 1056) != 2: the cap fits in 128 bits
  refine (lr_cmp_spec M.cmp _ _ _ ?_ ?_ ?_).mono ?_
  · g0_side
  · g0_side
  · g0_side
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  g0_norm_goal
  rw [hw, hW2', c2']
  by_cases h2 : C ≤ U128MAX
  case neg =>
    simp only [cmpCode_ne_two, h2, ite_false]
    repeat sx_step
    exact ⟨4, m2, c2, rfl, rfl, by simp [Matches, setSupplyCapL, h1, h2, errCode, hR2]⟩
  simp only [cmpCode_ne_two, h2, ite_true]
  repeat sx_step
  -- put(supply_cap, w, w, a)
  refine (H.put _ S _ _ _ _ ?_ ?_).mono ?_
  · exact hR2
  · g0_side
  rintro o τ ⟨⟨r, rfl⟩, m3, c3, rfl, hR3, hF3⟩
  simp only [Post.bind_ok']
  g0_norm hR3
  rw [hw, z2, c2'] at hR3
  repeat sx_step
  exact ⟨0, m3, c3, rfl, rfl, by simp [Matches, setSupplyCapL, h1, h2, hR3]⟩

end Gen0

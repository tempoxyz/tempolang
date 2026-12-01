/-
  tip20_core's ops as the ledger semantics runs them (Ledger.Semantics over
  Ledger.Specs.tip20_core), unfolded into the case splits the refinement
  proofs follow: transfer, mint, burn and transfer_from.
-/
import Ledger.Semantics
import Ledger.Specs.tip20_core

set_option linter.unusedSimpArgs false

namespace Gen0
open Ledger

/-- 2^256 - 1, the largest u256. -/
def UMAX : Nat := 2 ^ 256 - 1

def transferL (S : Store) (f t v : Nat) : Outcome × Store :=
  if S.get (4, t, 0) ≠ 0 then (.stop (.revert "InvalidRecipient"), S)
  else if ¬ v ≤ S.get (0, f, 0) then (.stop (.revert "InsufficientBalance"), S)
  else
    let S1 := S.set (0, f, 0) (S.get (0, f, 0) - v)
    if S1.get (0, t, 0) + v < 2 ^ 256 then (.ok, S1.set (0, t, 0) (S1.get (0, t, 0) + v))
    else (.stop .overflow, S)

def mintL (S : Store) (t v : Nat) : Outcome × Store :=
  if S.get (4, t, 0) ≠ 0 then (.stop (.revert "InvalidRecipient"), S)
  else if ¬ S.get (2, 0, 0) ≤ UMAX then (.stop .underflow, S)
  else if ¬ v ≤ UMAX - S.get (2, 0, 0) then (.stop (.revert "UnderOverflow"), S)
  else if ¬ S.get (2, 0, 0) ≤ S.get (3, 0, 0) then (.stop .underflow, S)
  else if ¬ v ≤ S.get (3, 0, 0) - S.get (2, 0, 0) then (.stop (.revert "SupplyCapExceeded"), S)
  else if ¬ S.get (2, 0, 0) + v < 2 ^ 256 then (.stop .overflow, S)
  else
    let S1 := S.set (2, 0, 0) (S.get (2, 0, 0) + v)
    if S1.get (0, t, 0) + v < 2 ^ 256 then (.ok, S1.set (0, t, 0) (S1.get (0, t, 0) + v))
    else (.stop .overflow, S)

def burnL (S : Store) (f v : Nat) : Outcome × Store :=
  if ¬ v ≤ S.get (0, f, 0) then (.stop (.revert "InsufficientBalance"), S)
  else
    let S1 := S.set (0, f, 0) (S.get (0, f, 0) - v)
    if v ≤ S1.get (2, 0, 0) then (.ok, S1.set (2, 0, 0) (S1.get (2, 0, 0) - v))
    else (.stop .underflow, S)

def transferFromL (S : Store) (sp f t v : Nat) : Outcome × Store :=
  if S.get (4, t, 0) ≠ 0 then (.stop (.revert "InvalidRecipient"), S)
  else if ¬ v ≤ S.get (1, f, sp) then (.stop (.revert "InsufficientAllowance"), S)
  else if ¬ v ≤ S.get (0, f, 0) then (.stop (.revert "InsufficientBalance"), S)
  else
    let S1 := if S.get (1, f, sp) ≠ UMAX then S.set (1, f, sp) (S.get (1, f, sp) - v) else S
    if ¬ v ≤ S1.get (0, f, 0) then (.stop .underflow, S)
    else
      let S2 := S1.set (0, f, 0) (S1.get (0, f, 0) - v)
      if S2.get (0, t, 0) + v < 2 ^ 256 then (.ok, S2.set (0, t, 0) (S2.get (0, t, 0) + v))
      else (.stop .overflow, S)

section
open Ledger.Specs

/-- tip20_core.tl's transfer, as Ledger.Specs.tip20_core has it. -/
def opTransfer : Op :=
  { name := "transfer",
    params := [{ name := "from", ty := 0, role := 0 },
               { name := "to", ty := 0, role := 0 },
               { name := "amount", ty := 1, role := 0 }],
    body := [Ledger.Stmt.require
               [{ op := Ledger.Cmp.eq,
                  l := Ledger.Expr.cell 4 (Ledger.Expr.arg 1) (Ledger.Expr.lit 0),
                  r := Ledger.Expr.lit 0 }]
               "InvalidRecipient",
             Ledger.Stmt.require
               [{ op := Ledger.Cmp.le,
                  l := Ledger.Expr.arg 2,
                  r := Ledger.Expr.cell 0 (Ledger.Expr.arg 0) (Ledger.Expr.lit 0) }]
               "InsufficientBalance",
             Ledger.Stmt.assign
               0
               (Ledger.Expr.arg 0)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.sub)
               (Ledger.Expr.arg 2),
             Ledger.Stmt.assign
               0
               (Ledger.Expr.arg 1)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.add)
               (Ledger.Expr.arg 2)] }

theorem opTransfer_eq : tip20_core.op? "transfer" = some opTransfer := rfl

/-- tip20_core.tl's mint, as Ledger.Specs.tip20_core has it. -/
def opMint : Op :=
  { name := "mint",
    params := [{ name := "to", ty := 0, role := 0 },
               { name := "amount", ty := 1, role := 0 }],
    body := [Ledger.Stmt.require
               [{ op := Ledger.Cmp.eq,
                  l := Ledger.Expr.cell 4 (Ledger.Expr.arg 0) (Ledger.Expr.lit 0),
                  r := Ledger.Expr.lit 0 }]
               "InvalidRecipient",
             Ledger.Stmt.require
               [{ op := Ledger.Cmp.le,
                  l := Ledger.Expr.arg 1,
                  r := Ledger.Expr.sub
                         (Ledger.Expr.lit
                           115792089237316195423570985008687907853269984665640564039457584007913129639935)
                         (Ledger.Expr.cell 2 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0)) }]
               "UnderOverflow",
             Ledger.Stmt.require
               [{ op := Ledger.Cmp.le,
                  l := Ledger.Expr.arg 1,
                  r := Ledger.Expr.sub
                         (Ledger.Expr.cell 3 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0))
                         (Ledger.Expr.cell 2 (Ledger.Expr.lit 0) (Ledger.Expr.lit 0)) }]
               "SupplyCapExceeded",
             Ledger.Stmt.assign
               2
               (Ledger.Expr.lit 0)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.add)
               (Ledger.Expr.arg 1),
             Ledger.Stmt.assign
               0
               (Ledger.Expr.arg 0)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.add)
               (Ledger.Expr.arg 1)] }

theorem opMint_eq : tip20_core.op? "mint" = some opMint := rfl

/-- tip20_core.tl's burn, as Ledger.Specs.tip20_core has it. -/
def opBurn : Op :=
  { name := "burn",
    params := [{ name := "from", ty := 0, role := 0 },
               { name := "amount", ty := 1, role := 0 }],
    body := [Ledger.Stmt.require
               [{ op := Ledger.Cmp.le,
                  l := Ledger.Expr.arg 1,
                  r := Ledger.Expr.cell 0 (Ledger.Expr.arg 0) (Ledger.Expr.lit 0) }]
               "InsufficientBalance",
             Ledger.Stmt.assign
               0
               (Ledger.Expr.arg 0)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.sub)
               (Ledger.Expr.arg 1),
             Ledger.Stmt.assign
               2
               (Ledger.Expr.lit 0)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.sub)
               (Ledger.Expr.arg 1)] }

theorem opBurn_eq : tip20_core.op? "burn" = some opBurn := rfl

/-- tip20_core.tl's transfer_from, as Ledger.Specs.tip20_core has it. -/
def opTransferFrom : Op :=
  { name := "transfer_from",
    params := [{ name := "spender", ty := 0, role := 0 },
               { name := "from", ty := 0, role := 0 },
               { name := "to", ty := 0, role := 0 },
               { name := "amount", ty := 1, role := 0 }],
    body := [Ledger.Stmt.require
               [{ op := Ledger.Cmp.eq,
                  l := Ledger.Expr.cell 4 (Ledger.Expr.arg 2) (Ledger.Expr.lit 0),
                  r := Ledger.Expr.lit 0 }]
               "InvalidRecipient",
             Ledger.Stmt.require
               [{ op := Ledger.Cmp.le,
                  l := Ledger.Expr.arg 3,
                  r := Ledger.Expr.cell 1 (Ledger.Expr.arg 1) (Ledger.Expr.arg 0) }]
               "InsufficientAllowance",
             Ledger.Stmt.require
               [{ op := Ledger.Cmp.le,
                  l := Ledger.Expr.arg 3,
                  r := Ledger.Expr.cell 0 (Ledger.Expr.arg 1) (Ledger.Expr.lit 0) }]
               "InsufficientBalance",
             Ledger.Stmt.ite
               [{ op := Ledger.Cmp.ne,
                  l := Ledger.Expr.cell 1 (Ledger.Expr.arg 1) (Ledger.Expr.arg 0),
                  r := Ledger.Expr.lit
                         115792089237316195423570985008687907853269984665640564039457584007913129639935 }]
               [Ledger.Stmt.assign
                  1
                  (Ledger.Expr.arg 1)
                  (Ledger.Expr.arg 0)
                  (Ledger.AOp.sub)
                  (Ledger.Expr.arg 3)]
               [],
             Ledger.Stmt.assign
               0
               (Ledger.Expr.arg 1)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.sub)
               (Ledger.Expr.arg 3),
             Ledger.Stmt.assign
               0
               (Ledger.Expr.arg 2)
               (Ledger.Expr.lit 0)
               (Ledger.AOp.add)
               (Ledger.Expr.arg 3)] }

theorem opTransferFrom_eq : tip20_core.op? "transfer_from" = some opTransferFrom := rfl


theorem u128_tip20_core (st : Nat) : tip20_core.u128 st = false := by
  unfold Spec.u128
  rcases st with _ | _ | _ | _ | _ | st <;> rfl

/-- Close a case of an op's run once its conditions are hypotheses. -/
syntax "ledger_close" : tactic
macro_rules
  | `(tactic| ledger_close) => `(tactic| ((try simp only [UMAX, W256, Nat.reducePow, Nat.reduceSub] at *); simp [*]))

theorem transfer_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Store) :
    runOp tip20_core opTransfer args arrs S = transferL S (args 0) (args 1) (args 2) := by
  simp only [runOp, opTransfer, execB, execS, evalCond, Ctx.eval, evalE, assignStep, AOp.apply, Cmp.holds,
    u128_tip20_core, transferL, W256, UMAX, bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]
  by_cases h1 : S.get (4, args 1, 0) = 0 <;> by_cases h2 : args 2 ≤ S.get (0, args 0, 0) <;>
    by_cases h3 : (S.set (0, args 0, 0) (S.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2 < W256 <;>
    ledger_close

theorem mint_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Store) :
    runOp tip20_core opMint args arrs S = mintL S (args 0) (args 1) := by
  simp only [runOp, opMint, execB, execS, evalCond, Ctx.eval, evalE, assignStep, AOp.apply, Cmp.holds,
    u128_tip20_core, mintL, W256, UMAX, bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]
  by_cases h1 : S.get (4, args 0, 0) = 0
  · by_cases h2 : S.get (2, 0, 0) ≤ UMAX
    · by_cases h3 : args 1 ≤ UMAX - S.get (2, 0, 0)
      · by_cases h4 : S.get (2, 0, 0) ≤ S.get (3, 0, 0)
        · by_cases h5 : args 1 ≤ S.get (3, 0, 0) - S.get (2, 0, 0)
          · by_cases h6 : S.get (2, 0, 0) + args 1 < W256
            · by_cases h7 : (S.set (2, 0, 0) (S.get (2, 0, 0) + args 1)).get (0, args 0, 0) + args 1 < W256 <;>
                ledger_close
            · ledger_close
          · ledger_close
        · ledger_close
      · ledger_close
    · ledger_close
  · ledger_close

theorem burn_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Store) :
    runOp tip20_core opBurn args arrs S = burnL S (args 0) (args 1) := by
  simp only [runOp, opBurn, execB, execS, evalCond, Ctx.eval, evalE, assignStep, AOp.apply, Cmp.holds,
    u128_tip20_core, burnL, W256, UMAX, bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]
  by_cases h1 : args 1 ≤ S.get (0, args 0, 0) <;>
    by_cases h2 : args 1 ≤ (S.set (0, args 0, 0) (S.get (0, args 0, 0) - args 1)).get (2, 0, 0) <;>
    ledger_close

theorem transfer_from_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Store) :
    runOp tip20_core opTransferFrom args arrs S = transferFromL S (args 0) (args 1) (args 2) (args 3) := by
  simp only [runOp, opTransferFrom, execB, execS, evalCond, Ctx.eval, evalE, assignStep, AOp.apply, Cmp.holds,
    u128_tip20_core, transferFromL, W256, UMAX, bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]
  by_cases h1 : S.get (4, args 2, 0) = 0
  · by_cases h2 : args 3 ≤ S.get (1, args 1, args 0)
    · by_cases h3 : args 3 ≤ S.get (0, args 1, 0)
      · by_cases h4 : S.get (1, args 1, args 0) = UMAX
        · rw [h4] at h2
          by_cases h6 : (S.set (0, args 1, 0) (S.get (0, args 1, 0) - args 3)).get (0, args 2, 0) + args 3 < W256 <;>
            ledger_close
        · by_cases h5 : args 3 ≤ (S.set (1, args 1, args 0) (S.get (1, args 1, args 0) - args 3)).get (0, args 1, 0)
          · by_cases h6 : ((S.set (1, args 1, args 0) (S.get (1, args 1, args 0) - args 3)).set (0, args 1, 0)
                (((S.set (1, args 1, args 0) (S.get (1, args 1, args 0) - args 3)).get (0, args 1, 0)) - args 3)).get
                (0, args 2, 0) + args 3 < W256 <;>
              ledger_close
          · ledger_close
      · ledger_close
    · ledger_close
  · ledger_close

end

end Gen0

/-
  tip403_registry's is_authorized_as as the ledger runs it: a closed form (iaRes), proved block by
  block. The spec repeats one check of a compound policy's sub-policy (the cell st at the policy
  id): iaLB st (ALLOW_ALL, REJECT_ALL, the existence check from T2, then the membership), iaLL
  (the same with the type read into a local first) and iaLY (the pre-T2 recipient read after a
  failed sender, which always leaves auth_out false).
-/
import Gen0.T403.Views

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0

/-! The spec's blocks. -/

/-- auth_out = v -/
def iaOut (v : Nat) : Ledger.Stmt := .assign 17 (.lit 0) (.lit 0) .set (.lit v)
/-- l == r -/
def iaEq (l r : Ledger.Expr) : Ledger.Atom := { op := .eq, l, r }
/-- The cell st at the policy id (a compound policy's sub-policy). -/
def iaLc (st : Nat) : Ledger.Expr := .cell st (.arg 0) (.lit 0)
/-- pre_t2 -/
def iaT2 : Ledger.Expr := .cell 25 (.lit 0) (.lit 0)

/-- The existence check from T2 of policy x (an all-zero whitelist past the counter). -/
def iaLG (x : Ledger.Expr) : Ledger.Stmt :=
  .ite [iaEq iaT2 (.lit 0), iaEq (.cell 1 x (.lit 0)) (.lit 0), iaEq (.cell 2 x (.lit 0)) (.lit 0)]
    [.require [{ op := .lt, l := x, r := .cell 0 (.lit 0) (.lit 0) }] "PolicyNotFound"] []

/-- The same with the type in local i. -/
def iaLGl (i : Nat) (x : Ledger.Expr) : Ledger.Stmt :=
  .ite [iaEq iaT2 (.lit 0), iaEq (.loc i) (.lit 0), iaEq (.cell 2 x (.lit 0)) (.lit 0)]
    [.require [{ op := .lt, l := x, r := .cell 0 (.lit 0) (.lit 0) }] "PolicyNotFound"] []

/-- Membership of the user in simple policy x. -/
def iaLS (x : Ledger.Expr) : Ledger.Stmt :=
  .ite [iaEq (.cell 3 x (.arg 1)) (.lit 1)]
    [.ite [iaEq (.cell 1 x (.lit 0)) (.lit 0)] [iaOut 1] [iaOut 0]]
    [.ite [iaEq (.cell 1 x (.lit 0)) (.lit 0)] [iaOut 0] [iaOut 1]]

/-- The sub-policy check of the cell st. -/
def iaLB (st : Nat) : List Ledger.Stmt :=
  [.ite [iaEq (iaLc st) (.lit 1)] [iaOut 1]
    [.ite [iaEq (iaLc st) (.lit 0)] [iaOut 0] [iaLG (iaLc st), iaLS (iaLc st)]]]

/-- The same with the type read into local i first. -/
def iaLL (i st : Nat) : List Ledger.Stmt :=
  [.ite [iaEq (iaLc st) (.lit 1)] [iaOut 1]
    [.ite [iaEq (iaLc st) (.lit 0)] [iaOut 0]
      [.letL i (.cell 1 (iaLc st) (.lit 0)), iaLGl i (iaLc st), iaLS (iaLc st)]]]

/-- The pre-T2 read of the sub-policy st after a failed sender: auth_out stays false. -/
def iaLY (st : Nat) : List Ledger.Stmt :=
  [.ite [iaEq iaT2 (.lit 1)]
    [.ite [iaEq (iaLc st) (.lit 1)] [iaOut 0]
      [.ite [iaEq (iaLc st) (.lit 0)] [iaOut 0]
        [iaLG (iaLc st), iaOut 0, .ite [iaEq (.cell 1 (iaLc st) (.lit 0)) (.lit 0)] [iaOut 0] [],
         .ite [iaEq (.cell 3 (iaLc st) (.arg 1)) (.lit 1)] [iaOut 0] []]]]
    [iaOut 0]]

/-- A transfer's sender passed or failed (sender policy cell 4, recipient cell 5). -/
def iaLTS : List Ledger.Stmt :=
  [.ite [iaEq (.cell 3 (iaLc 4) (.arg 1)) (.lit 1)]
    [.ite [iaEq (.cell 1 (iaLc 4) (.lit 0)) (.lit 0)] (iaLL 0 5) (iaLY 5)]
    [.ite [iaEq (.cell 1 (iaLc 4) (.lit 0)) (.lit 0)] (iaLY 5) (iaLL 1 5)]]

/-- A compound policy asked as Transfer. -/
def iaLTr : List Ledger.Stmt :=
  [.ite [iaEq (iaLc 4) (.lit 1)] (iaLB 5)
    [.ite [iaEq (iaLc 4) (.lit 0)] (iaLY 5) (iaLG (iaLc 4) :: iaLTS)]]

/-- A compound policy. -/
def iaLComp : List Ledger.Stmt :=
  [.ite [{ op := .ne, l := .arg 2, r := .lit 4 }, iaEq iaT2 (.lit 0)]
    [.ite [iaEq (.arg 2) (.lit 2)] (iaLB 5) [.ite [iaEq (.arg 2) (.lit 3)] (iaLB 6) (iaLB 4)]]
    iaLTr]

/-- A simple policy's type check (Panic before T2, InvalidPolicyType from it). -/
def iaLRg : Ledger.Stmt :=
  .ite [iaEq iaT2 (.lit 1)]
    [.require [{ op := .le, l := .cell 1 (.arg 0) (.lit 0), r := .lit 1 }] "UnderOverflow"]
    [.require [{ op := .le, l := .cell 1 (.arg 0) (.lit 0), r := .lit 1 }] "InvalidPolicyType"]

/-- A simple policy. -/
def iaLSimple : List Ledger.Stmt :=
  [iaLG (.arg 0),
   .ite [iaEq (.cell 3 (.arg 0) (.arg 1)) (.lit 1)]
    [.ite [iaEq (.cell 1 (.arg 0) (.lit 0)) (.lit 0)] [iaOut 1] [iaLRg, iaOut 0]]
    [.ite [iaEq (.cell 1 (.arg 0) (.lit 0)) (.lit 0)] [iaOut 0] [iaLRg, iaOut 1]]]

/-- The receive-policy guard's address. -/
def iaGuard : Nat := 1010758975378201963266964894989514336897056374784

theorem ia_body : op_is_authorized_as.body =
    [.ite [iaEq (.cell 26 (.lit 0) (.lit 0)) (.lit 0), iaEq (.arg 1) (.lit iaGuard)] [iaOut 1]
      [.ite [iaEq (.arg 0) (.lit 1)] [iaOut 1]
        [.ite [iaEq (.arg 0) (.lit 0)] [iaOut 0]
          [.ite [iaEq (.cell 1 (.arg 0) (.lit 0)) (.lit 2)] iaLComp iaLSimple]]]] := rfl

/-! The closed forms. -/

/-- auth_out = v, completed. -/
def iaO (S : Ledger.Store) (v : Nat) : Ledger.Outcome × Ledger.Store := (.ok, S.set (17, 0, 0) v)

/-- The existence check from T2 fails for policy x. -/
def iaGF (S : Ledger.Store) (x : Nat) : Prop :=
  S.get (25, 0, 0) = 0 ∧ S.get (1, x, 0) = 0 ∧ S.get (2, x, 0) = 0 ∧ ¬ x < S.get (0, 0, 0)

instance (S : Ledger.Store) (x : Nat) : Decidable (iaGF S x) := by unfold iaGF; infer_instance

/-- PolicyNotFound. -/
def iaNF (S : Ledger.Store) : Ledger.Outcome × Ledger.Store := (.stop (.revert "PolicyNotFound"), S)

/-- Membership of user u in simple policy x. -/
def iaSetR (S : Ledger.Store) (x u : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (3, x, u) = 1 then (if S.get (1, x, 0) = 0 then iaO S 1 else iaO S 0)
  else (if S.get (1, x, 0) = 0 then iaO S 0 else iaO S 1)

/-- The sub-policy check of x. -/
def iaSubR (S : Ledger.Store) (x u : Nat) : Ledger.Outcome × Ledger.Store :=
  if x = 1 then iaO S 1 else if x = 0 then iaO S 0 else if iaGF S x then iaNF S else iaSetR S x u

/-- The pre-T2 read's writes once its existence check passed. -/
def iaYTail (S : Ledger.Store) (x u : Nat) : Ledger.Outcome × Ledger.Store :=
  (.ok, if S.get (3, x, u) = 1 then
      (if S.get (1, x, 0) = 0 then (S.set (17, 0, 0) 0).set (17, 0, 0) 0 else S.set (17, 0, 0) 0).set (17, 0, 0) 0
    else (if S.get (1, x, 0) = 0 then (S.set (17, 0, 0) 0).set (17, 0, 0) 0 else S.set (17, 0, 0) 0))

/-- The pre-T2 read of x after a failed sender. -/
def iaYR (S : Ledger.Store) (x u : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (25, 0, 0) = 1 then
    (if x = 1 then iaO S 0 else if x = 0 then iaO S 0 else if iaGF S x then iaNF S else iaYTail S x u)
  else iaO S 0

/-- A compound policy asked as Transfer (sender s, recipient r). -/
def iaTrR (S : Ledger.Store) (s r u : Nat) : Ledger.Outcome × Ledger.Store :=
  if s = 1 then iaSubR S r u
  else if s = 0 then iaYR S r u
  else if iaGF S s then iaNF S
  else if S.get (3, s, u) = 1 then (if S.get (1, s, 0) = 0 then iaSubR S r u else iaYR S r u)
  else (if S.get (1, s, 0) = 0 then iaYR S r u else iaSubR S r u)

/-- A compound policy. -/
def iaCompR (S : Ledger.Store) (A0 A1 A2 : Nat) : Ledger.Outcome × Ledger.Store :=
  if A2 ≠ 4 ∧ S.get (25, 0, 0) = 0 then
    (if A2 = 2 then iaSubR S (S.get (5, A0, 0)) A1
     else if A2 = 3 then iaSubR S (S.get (6, A0, 0)) A1
     else iaSubR S (S.get (4, A0, 0)) A1)
  else iaTrR S (S.get (4, A0, 0)) (S.get (5, A0, 0)) A1

/-- A simple policy's type check before X. -/
def iaRgR (S : Ledger.Store) (A0 : Nat) (X : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if S.get (25, 0, 0) = 1 then (if S.get (1, A0, 0) ≤ 1 then X else (.stop (.revert "UnderOverflow"), S))
  else (if S.get (1, A0, 0) ≤ 1 then X else (.stop (.revert "InvalidPolicyType"), S))

/-- A simple policy. -/
def iaSimpleR (S : Ledger.Store) (A0 A1 : Nat) : Ledger.Outcome × Ledger.Store :=
  if iaGF S A0 then iaNF S
  else if S.get (3, A0, A1) = 1 then (if S.get (1, A0, 0) = 0 then iaO S 1 else iaRgR S A0 (iaO S 0))
  else (if S.get (1, A0, 0) = 0 then iaO S 0 else iaRgR S A0 (iaO S 1))

/-- is_authorized_as as the ledger runs it. -/
def iaRes (S : Ledger.Store) (A0 A1 A2 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (26, 0, 0) = 0 ∧ A1 = iaGuard then iaO S 1
  else if A0 = 1 then iaO S 1
  else if A0 = 0 then iaO S 0
  else if S.get (1, A0, 0) = 2 then iaCompR S A0 A1 A2
  else iaSimpleR S A0 A1

/-! The blocks, run. -/

/-- The op's starting context. -/
abbrev iaCx (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) : Ledger.Ctx :=
  { store := S, args, locs := fun _ => 0, arrs, writes := 0 }

theorem ia_bnil (u : Nat → Bool) (x : Except Ledger.Stop Ledger.Ctx) : Except.bind x (Ledger.execB u []) = x := by
  cases x <;> rfl

theorem ia_LB_run (st : Nat) (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    t4_res S (Except.bind (.ok (iaCx S args arrs)) (Ledger.execB Ledger.Specs.tip403_registry.u128 (iaLB st))) =
      iaSubR S (S.get (st, args 0, 0)) (args 1) := by
  simp only [iaLB, iaLG, iaLS, iaOut, iaEq, iaLc, iaT2, iaSubR, iaSetR, iaGF, iaO, iaNF]
  by_cases h1 : S.get (st, args 0, 0) = 1
  · t4_run
  by_cases h2 : S.get (st, args 0, 0) = 0
  · t4_run
  by_cases h3 : S.get (25, 0, 0) = 0 <;> by_cases h4 : S.get (1, S.get (st, args 0, 0), 0) = 0 <;>
    by_cases h5 : S.get (2, S.get (st, args 0, 0), 0) = 0 <;>
    by_cases h6 : S.get (st, args 0, 0) < S.get (0, 0, 0) <;>
    by_cases h7 : S.get (3, S.get (st, args 0, 0), args 1) = 1 <;> t4_run

/-- t4_run with the block lemmas (as hypotheses). -/
syntax "ia_run" : tactic
macro_rules
  | `(tactic| ia_run) => `(tactic| simp [t4_res_ok, t4_res_err, ↓t4_step, ↓t4_stop, t4_err,
      t4_req, t4_letL, t4_asg, t4_ite, t4_bind_ok', t4_bind_err', t4_ite_bind, t4_res_ite, t4_bind_ite, ia_bnil,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_tip403_registry, Ledger.W256, Ledger.Store.get_set, *])

theorem ia_LL_run (i st : Nat) (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    t4_res S (Except.bind (.ok (iaCx S args arrs)) (Ledger.execB Ledger.Specs.tip403_registry.u128 (iaLL i st))) =
      iaSubR S (S.get (st, args 0, 0)) (args 1) := by
  simp only [iaLL, iaLGl, iaLS, iaOut, iaEq, iaLc, iaT2, iaSubR, iaSetR, iaGF, iaO, iaNF]
  by_cases h1 : S.get (st, args 0, 0) = 1
  · ia_run
  by_cases h2 : S.get (st, args 0, 0) = 0
  · ia_run
  by_cases h3 : S.get (25, 0, 0) = 0 <;> by_cases h4 : S.get (1, S.get (st, args 0, 0), 0) = 0 <;>
    by_cases h5 : S.get (2, S.get (st, args 0, 0), 0) = 0 <;>
    by_cases h6 : S.get (st, args 0, 0) < S.get (0, 0, 0) <;>
    by_cases h7 : S.get (3, S.get (st, args 0, 0), args 1) = 1 <;> ia_run

theorem ia_LY_run (st : Nat) (hst : st ≠ 17) (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    t4_res S (Except.bind (.ok (iaCx S args arrs)) (Ledger.execB Ledger.Specs.tip403_registry.u128 (iaLY st))) =
      iaYR S (S.get (st, args 0, 0)) (args 1) := by
  simp only [iaLY, iaLG, iaOut, iaEq, iaLc, iaT2, iaYR, iaYTail, iaGF, iaO, iaNF]
  by_cases h0 : S.get (25, 0, 0) = 1
  case neg => ia_run
  by_cases h1 : S.get (st, args 0, 0) = 1
  · ia_run
  by_cases h2 : S.get (st, args 0, 0) = 0
  · ia_run
  by_cases h4 : S.get (1, S.get (st, args 0, 0), 0) = 0 <;>
    by_cases h5 : S.get (2, S.get (st, args 0, 0), 0) = 0 <;>
    by_cases h6 : S.get (st, args 0, 0) < S.get (0, 0, 0) <;>
    by_cases h7 : S.get (3, S.get (st, args 0, 0), args 1) = 1 <;> ia_run

theorem ia_LTS_run (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    t4_res S (Except.bind (.ok (iaCx S args arrs)) (Ledger.execB Ledger.Specs.tip403_registry.u128 iaLTS)) =
      if S.get (3, S.get (4, args 0, 0), args 1) = 1 then
        (if S.get (1, S.get (4, args 0, 0), 0) = 0 then iaSubR S (S.get (5, args 0, 0)) (args 1)
         else iaYR S (S.get (5, args 0, 0)) (args 1))
      else (if S.get (1, S.get (4, args 0, 0), 0) = 0 then iaYR S (S.get (5, args 0, 0)) (args 1)
         else iaSubR S (S.get (5, args 0, 0)) (args 1)) := by
  have e1 := ia_LL_run 0 5 S args arrs
  have e2 := ia_LL_run 1 5 S args arrs
  have e3 := ia_LY_run 5 (by decide) S args arrs
  simp only [iaLTS, iaEq, iaLc]
  by_cases h1 : S.get (3, S.get (4, args 0, 0), args 1) = 1 <;>
    by_cases h2 : S.get (1, S.get (4, args 0, 0), 0) = 0 <;> ia_run


theorem ia_LTr_run (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    t4_res S (Except.bind (.ok (iaCx S args arrs)) (Ledger.execB Ledger.Specs.tip403_registry.u128 iaLTr)) =
      iaTrR S (S.get (4, args 0, 0)) (S.get (5, args 0, 0)) (args 1) := by
  have e1 := ia_LB_run 5 S args arrs
  have e2 := ia_LY_run 5 (by decide) S args arrs
  have e3 := ia_LTS_run S args arrs
  simp only [iaLTr, iaLG, iaEq, iaLc, iaT2, iaTrR, iaGF, iaNF]
  by_cases h1 : S.get (4, args 0, 0) = 1
  · ia_run
  by_cases h2 : S.get (4, args 0, 0) = 0
  · ia_run
  by_cases h3 : S.get (25, 0, 0) = 0 <;> by_cases h4 : S.get (1, S.get (4, args 0, 0), 0) = 0 <;>
    by_cases h5 : S.get (2, S.get (4, args 0, 0), 0) = 0 <;>
    by_cases h6 : S.get (4, args 0, 0) < S.get (0, 0, 0) <;> ia_run

theorem ia_LComp_run (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    t4_res S (Except.bind (.ok (iaCx S args arrs)) (Ledger.execB Ledger.Specs.tip403_registry.u128 iaLComp)) =
      iaCompR S (args 0) (args 1) (args 2) := by
  have e4 := ia_LB_run 4 S args arrs
  have e5 := ia_LB_run 5 S args arrs
  have e6 := ia_LB_run 6 S args arrs
  have e7 := ia_LTr_run S args arrs
  simp only [iaLComp, iaEq, iaT2, iaCompR]
  by_cases h1 : args 2 = 4
  · ia_run
  by_cases h2 : S.get (25, 0, 0) = 0
  case neg => ia_run
  by_cases h3 : args 2 = 2
  · ia_run
  by_cases h4 : args 2 = 3 <;> ia_run

theorem ia_LSimple_run (S : Ledger.Store) (args : Nat → Nat) (arrs : Nat → List Nat) :
    t4_res S (Except.bind (.ok (iaCx S args arrs)) (Ledger.execB Ledger.Specs.tip403_registry.u128 iaLSimple)) =
      iaSimpleR S (args 0) (args 1) := by
  simp only [iaLSimple, iaLG, iaLRg, iaOut, iaEq, iaT2, iaSimpleR, iaRgR, iaGF, iaNF, iaO]
  by_cases h3 : S.get (25, 0, 0) = 0 <;> by_cases h4 : S.get (1, args 0, 0) = 0 <;>
    by_cases h5 : S.get (2, args 0, 0) = 0 <;>
    by_cases h6 : args 0 < S.get (0, 0, 0) <;>
    by_cases h7 : S.get (3, args 0, args 1) = 1 <;>
    by_cases h8 : S.get (25, 0, 0) = 1 <;>
    by_cases h9 : S.get (1, args 0, 0) ≤ 1 <;> ia_run

/-- is_authorized_as as the ledger runs it. -/
theorem is_authorized_as_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_is_authorized_as args arrs S = iaRes S (args 0) (args 1) (args 2) := by
  have e1 := ia_LComp_run S args arrs
  have e2 := ia_LSimple_run S args arrs
  rw [t4_runOp, ia_body]
  simp only [iaEq, iaOut, iaRes, iaO]
  by_cases h1 : S.get (26, 0, 0) = 0 ∧ args 1 = iaGuard
  · obtain ⟨h1, h1'⟩ := h1
    ia_run
  by_cases h2 : args 0 = 1
  · ia_run <;> (intro ha hb; exact absurd ⟨ha, hb⟩ h1)
  by_cases h3 : args 0 = 0
  · ia_run <;> (intro ha hb; exact absurd ⟨ha, hb⟩ h1)
  by_cases h4 : S.get (1, args 0, 0) = 2 <;> ia_run <;> (intro ha hb; exact absurd ⟨ha, hb⟩ h1)

end Gen0.T403

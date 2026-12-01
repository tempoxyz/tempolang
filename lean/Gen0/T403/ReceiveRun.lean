/-
  check_receive_policy's ledger op in closed form (rcRes), from its spec blocks (the pass, the fail
  with a reason, the recovery authority, the type check, the sender policy), each evaluated once.
-/
import Gen0.T403.ReceiveBlk

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Ledger (Expr Stmt Atom Cmp AOp)

/-- A cell of the receiver (argument 2). -/
def rcLC (st : Nat) : Expr := .cell st (.arg 2) (.lit 0)
def rcLEq (l : Expr) (v : Nat) : Atom := { op := .eq, l := l, r := .lit v }
def rcLAs (st : Nat) (e : Expr) : Stmt := .assign st (.lit 0) (.lit 0) .set e

def rcLR : Stmt :=
  .ite [rcLEq (rcLC 12) 1] [rcLAs 19 (.arg 2)] [.ite [rcLEq (rcLC 12) 2] [rcLAs 19 (rcLC 13)] [rcLAs 19 (.lit 0)]]
def rcLF (v : Nat) : List Stmt := [rcLAs 17 (.lit 0), rcLAs 18 (.lit v), rcLR]
def rcLP : List Stmt := [rcLAs 17 (.lit 1), rcLAs 18 (.lit 0), rcLAs 19 (.lit 0)]
def rcLTC (st : Nat) : Stmt :=
  .ite [rcLEq (.cell 25 (.lit 0) (.lit 0)) 1]
    [.require [{ op := .le, l := rcLC st, r := .lit 1 }] "UnderOverflow"]
    [.require [{ op := .ne, l := rcLC st, r := .lit 2 }] "IncompatiblePolicyType",
     .require [{ op := .le, l := rcLC st, r := .lit 1 }] "InvalidPolicyType"]
def rcLSnd : List Stmt :=
  [.ite [rcLEq (rcLC 8) 0] (rcLF 2)
    [.ite [rcLEq (rcLC 8) 1] rcLP
      [.ite [rcLEq (.cell 3 (rcLC 8) (.arg 1)) 1]
        [.ite [rcLEq (rcLC 9) 0] rcLP (rcLTC 9 :: rcLF 2)]
        [.ite [rcLEq (rcLC 9) 0] (rcLF 2) (rcLTC 9 :: rcLP)]]]]
def rcLTop : List Stmt :=
  [.ite [rcLEq (.cell 7 (.arg 2) (.lit 0)) 0] rcLP
    [.ite [rcLEq (rcLC 10) 0] (rcLF 1)
      [.ite [rcLEq (rcLC 10) 1] rcLSnd
        [.ite [rcLEq (.cell 3 (rcLC 10) (.arg 0)) 1]
          [.ite [rcLEq (rcLC 11) 0] rcLSnd (rcLTC 11 :: rcLF 1)]
          [.ite [rcLEq (rcLC 11) 0] (rcLF 1) (rcLTC 11 :: rcLSnd)]]]]]

theorem rcLTop_eq : op_check_receive_policy.body = rcLTop := rfl


theorem rc_if_pos {c : Prop} [Decidable c] (h : c) {α : Sort _} (x y : α) : (if c then x else y) = x := by
  simp only [h, ite_true]
theorem rc_if_neg {c : Prop} [Decidable c] (h : ¬ c) {α : Sort _} (x y : α) : (if c then x else y) = y := by
  simp only [h, ite_false]

abbrev rcU : Nat → Bool := Ledger.Specs.tip403_registry.u128

def rcRv (n : String) (S : Ledger.Store) : Ledger.Outcome × Ledger.Store := (.stop (.revert n), S)
def rcPass (S : Ledger.Store) : Ledger.Outcome × Ledger.Store := (.ok, rcFin S 1 0 0)
def rcFail (S : Ledger.Store) (v A2 : Nat) : Ledger.Outcome × Ledger.Store := (.ok, rcFin S 0 v (rcRec S A2))

/-- The type check of type ty, then X. -/
def rcTc (S : Ledger.Store) (ty : Nat) (X : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if S.get (25, 0, 0) = 1 then (if ty ≤ 1 then X else rcRv "UnderOverflow" S)
  else if ty ≠ 2 then (if ty ≤ 1 then X else rcRv "InvalidPolicyType" S)
  else rcRv "IncompatiblePolicyType" S

/-- The sender policy of receiver A2 for sender A1. -/
def rcSndRes (S : Ledger.Store) (A1 A2 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (8, A2, 0) = 0 then rcFail S 2 A2
  else if S.get (8, A2, 0) = 1 then rcPass S
  else if S.get (3, S.get (8, A2, 0), A1) = 1 then
    (if S.get (9, A2, 0) = 0 then rcPass S else rcTc S (S.get (9, A2, 0)) (rcFail S 2 A2))
  else (if S.get (9, A2, 0) = 0 then rcFail S 2 A2 else rcTc S (S.get (9, A2, 0)) (rcPass S))

/-- check_receive_policy(token A0, sender A1, receiver A2). -/
def rcRes (S : Ledger.Store) (A0 A1 A2 : Nat) : Ledger.Outcome × Ledger.Store :=
  if S.get (7, A2, 0) = 0 then rcPass S
  else if S.get (10, A2, 0) = 0 then rcFail S 1 A2
  else if S.get (10, A2, 0) = 1 then rcSndRes S A1 A2
  else if S.get (3, S.get (10, A2, 0), A0) = 1 then
    (if S.get (11, A2, 0) = 0 then rcSndRes S A1 A2 else rcTc S (S.get (11, A2, 0)) (rcFail S 1 A2))
  else (if S.get (11, A2, 0) = 0 then rcFail S 1 A2 else rcTc S (S.get (11, A2, 0)) (rcSndRes S A1 A2))

theorem rc_bind_ok {ε α : Type} (x : Except ε α) : Except.bind x (fun c => .ok c) = x := by
  cases x <;> rfl

theorem rc_ite1 (c : Ledger.Ctx) (l : Expr) (v x : Nat) (t f : List Stmt) (h : c.eval l = .ok x) :
    Ledger.execB rcU [.ite [rcLEq l v] t f] c = if x = v then Ledger.execB rcU t c else Ledger.execB rcU f c := by
  have h' : Ledger.evalE c.store c.args c.locs l = .ok x := h
  by_cases hx : x = v
  · simp [Ledger.execB, Ledger.execS, Ledger.evalCond, rcLEq, h', Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds,
      bind, Except.bind, hx]
    cases Ledger.execB rcU t c <;> rfl
  · simp [Ledger.execB, Ledger.execS, Ledger.evalCond, rcLEq, h', Ledger.Ctx.eval, Ledger.evalE, Ledger.Cmp.holds,
      bind, Except.bind, hx]
    cases Ledger.execB rcU f c <;> rfl

theorem rc_lR (c : Ledger.Ctx) :
    Ledger.execB rcU [rcLR] c =
      .ok { c with store := c.store.set (19, 0, 0) (rcRec c.store (c.args 2)), writes := c.writes + 1 } := by
  by_cases h1 : c.store.get (12, c.args 2, 0) = 1
  · simp [rcLR, rcLC, rcLEq, rcLAs, rcRec, h1, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE,
      Ledger.Cmp.holds, Ledger.assignStep, Ledger.AOp.apply, u128_tip403_registry, bind, Except.bind]
  by_cases h2 : c.store.get (12, c.args 2, 0) = 2
  · simp [rcLR, rcLC, rcLEq, rcLAs, rcRec, h1, h2, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE,
      Ledger.Cmp.holds, Ledger.assignStep, Ledger.AOp.apply, u128_tip403_registry, bind, Except.bind]
  · simp [rcLR, rcLC, rcLEq, rcLAs, rcRec, h1, h2, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE,
      Ledger.Cmp.holds, Ledger.assignStep, Ledger.AOp.apply, u128_tip403_registry, bind, Except.bind]

theorem rc_lP (c : Ledger.Ctx) : Ledger.execB rcU rcLP c = .ok { c with store := rcFin c.store 1 0 0, writes := c.writes + 1 + 1 + 1 } := by
  simp [rcLP, rcLAs, rcFin, Ledger.execB, Ledger.execS, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply,
    u128_tip403_registry, bind, Except.bind]

theorem rc_lF (c : Ledger.Ctx) (v : Nat) :
    Ledger.execB rcU (rcLF v) c = .ok { c with store := rcFin c.store 0 v (rcRec c.store (c.args 2)), writes := c.writes + 1 + 1 + 1 } := by
  have e : ∀ c' : Ledger.Ctx, Ledger.execB rcU [rcLR] c' = _ := rc_lR
  simp only [rcLF, Ledger.execB, Ledger.execS, rcLAs, Ledger.assignStep, Ledger.Ctx.eval, Ledger.evalE, Ledger.AOp.apply,
    u128_tip403_registry, bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]
  have := rc_lR { c with store := (c.store.set (17, 0, 0) 0).set (18, 0, 0) v, writes := c.writes + 1 + 1 }
  simp only [Ledger.execB, bind, Except.bind] at this
  rw [this]
  simp [rcFin, rcRec, Ledger.Store.get_set]

theorem rc_lTC (st : Nat) (rest : List Stmt) (c : Ledger.Ctx) :
    t4_res c.store (Ledger.execB rcU (rcLTC st :: rest) c) =
      rcTc c.store (c.store.get (st, c.args 2, 0)) (t4_res c.store (Ledger.execB rcU rest c)) := by
  by_cases h25 : c.store.get (25, 0, 0) = 1 <;> by_cases hle : c.store.get (st, c.args 2, 0) ≤ 1 <;>
    by_cases h2 : c.store.get (st, c.args 2, 0) = 2 <;>
    simp [rcLTC, rcLC, rcLEq, rcTc, rcRv, t4_res, h25, hle, h2, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
      Ledger.evalE, Ledger.Cmp.holds, bind, Except.bind]


theorem rc_lSnd (c : Ledger.Ctx) :
    t4_res c.store (Ledger.execB rcU rcLSnd c) = rcSndRes c.store (c.args 1) (c.args 2) := by
  unfold rcLSnd rcSndRes
  rw [rc_ite1 c (rcLC 8) 0 (c.store.get (8, c.args 2, 0)) _ _ rfl]
  by_cases h1 : c.store.get (8, c.args 2, 0) = 0
  · rw [rc_if_pos h1, rc_if_pos h1, rc_lF]; rfl
  rw [rc_if_neg h1, rc_if_neg h1, rc_ite1 c (rcLC 8) 1 (c.store.get (8, c.args 2, 0)) _ _ rfl]
  by_cases h2 : c.store.get (8, c.args 2, 0) = 1
  · rw [rc_if_pos h2, rc_if_pos h2, rc_lP]; rfl
  rw [rc_if_neg h2, rc_if_neg h2,
    rc_ite1 c (.cell 3 (rcLC 8) (.arg 1)) 1 (c.store.get (3, c.store.get (8, c.args 2, 0), c.args 1)) _ _ rfl]
  by_cases h3 : c.store.get (3, c.store.get (8, c.args 2, 0), c.args 1) = 1
  · rw [rc_if_pos h3, rc_if_pos h3, rc_ite1 c (rcLC 9) 0 (c.store.get (9, c.args 2, 0)) _ _ rfl]
    by_cases h4 : c.store.get (9, c.args 2, 0) = 0
    · rw [rc_if_pos h4, rc_if_pos h4, rc_lP]; rfl
    · rw [rc_if_neg h4, rc_if_neg h4, rc_lTC, rc_lF]; rfl
  · rw [rc_if_neg h3, rc_if_neg h3, rc_ite1 c (rcLC 9) 0 (c.store.get (9, c.args 2, 0)) _ _ rfl]
    by_cases h4 : c.store.get (9, c.args 2, 0) = 0
    · rw [rc_if_pos h4, rc_if_pos h4, rc_lF]; rfl
    · rw [rc_if_neg h4, rc_if_neg h4, rc_lTC, rc_lP]; rfl

theorem rc_lTop (c : Ledger.Ctx) :
    t4_res c.store (Ledger.execB rcU rcLTop c) = rcRes c.store (c.args 0) (c.args 1) (c.args 2) := by
  unfold rcLTop rcRes
  rw [rc_ite1 c (.cell 7 (.arg 2) (.lit 0)) 0 (c.store.get (7, c.args 2, 0)) _ _ rfl]
  by_cases h0 : c.store.get (7, c.args 2, 0) = 0
  · rw [rc_if_pos h0, rc_if_pos h0, rc_lP]; rfl
  rw [rc_if_neg h0, rc_if_neg h0, rc_ite1 c (rcLC 10) 0 (c.store.get (10, c.args 2, 0)) _ _ rfl]
  by_cases h1 : c.store.get (10, c.args 2, 0) = 0
  · rw [rc_if_pos h1, rc_if_pos h1, rc_lF]; rfl
  rw [rc_if_neg h1, rc_if_neg h1, rc_ite1 c (rcLC 10) 1 (c.store.get (10, c.args 2, 0)) _ _ rfl]
  by_cases h2 : c.store.get (10, c.args 2, 0) = 1
  · rw [rc_if_pos h2, rc_if_pos h2, rc_lSnd]
  rw [rc_if_neg h2, rc_if_neg h2,
    rc_ite1 c (.cell 3 (rcLC 10) (.arg 0)) 1 (c.store.get (3, c.store.get (10, c.args 2, 0), c.args 0)) _ _ rfl]
  by_cases h3 : c.store.get (3, c.store.get (10, c.args 2, 0), c.args 0) = 1
  · rw [rc_if_pos h3, rc_if_pos h3, rc_ite1 c (rcLC 11) 0 (c.store.get (11, c.args 2, 0)) _ _ rfl]
    by_cases h4 : c.store.get (11, c.args 2, 0) = 0
    · rw [rc_if_pos h4, rc_if_pos h4, rc_lSnd]
    · rw [rc_if_neg h4, rc_if_neg h4, rc_lTC, rc_lF]; rfl
  · rw [rc_if_neg h3, rc_if_neg h3, rc_ite1 c (rcLC 11) 0 (c.store.get (11, c.args 2, 0)) _ _ rfl]
    by_cases h4 : c.store.get (11, c.args 2, 0) = 0
    · rw [rc_if_pos h4, rc_if_pos h4, rc_lF]; rfl
    · rw [rc_if_neg h4, rc_if_neg h4, rc_lTC, rc_lSnd]

theorem check_receive_policy_run (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.tip403_registry op_check_receive_policy args arrs S = rcRes S (args 0) (args 1) (args 2) := by
  rw [t4_runOp]
  exact rc_lTop { store := S, args, locs := fun _ => 0, arrs, writes := 0 }

end Gen0.T403

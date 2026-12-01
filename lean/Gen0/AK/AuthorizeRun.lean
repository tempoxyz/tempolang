/-
  The ledger side of account_keychain's authorize ops after the admin check, as closed forms:
  midRun (the key checks, both signature-type branches), postRun (the two whole-array verdicts),
  wRun (the witness check) and tailS (the five writes). Evaluated statement by statement
  (ak_step, ak_req, ak_ite), never with execB applied to a whole remaining body.
-/
import Gen0.AK.Admin

set_option linter.unusedSimpArgs false

namespace Gen0.AK

/-- A revert with name nm from S. -/
def rv (nm : String) (S : Ledger.Store) : Ledger.Outcome × Ledger.Store := (.stop (.revert nm), S)

/-- The two whole-array verdicts, then K. -/
def postRun (S : Ledger.Store) (K : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if S.get (22, 0, 0) ≠ 0 then rv "InvalidSpendingLimit" S
  else if S.get (23, 0, 0) ≠ 0 then rv "InvalidCallScope" S
  else K

/-- The key checks after the admin check, then K. -/
def midRun (S : Ledger.Store) (args : Nat → Nat) (K : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if S.get (19, args 0, 0) ≠ 0 then rv "InvalidKeyId" S
  else if args 1 = 0 then rv "ZeroPublicKey" S
  else if args 2 = 3 then
    (if args 1 = args 0 then rv "InvalidKeyId" S
     else if S.get (20, args 1, 0) ≠ 1 then rv "InvalidKeyId" S
     else if ¬ S.get (25, 0, 0) < args 3 then rv "ExpiryInPast" S
     else if S.get (6, args 0, args 1) ≠ 0 then rv "KeyAlreadyExists" S
     else if S.get (8, args 0, args 1) ≠ 0 then rv "KeyAlreadyRevoked" S
     else postRun S K)
  else
    (if ¬ S.get (25, 0, 0) < args 3 then rv "ExpiryInPast" S
     else if S.get (6, args 0, args 1) ≠ 0 then rv "KeyAlreadyExists" S
     else if S.get (8, args 0, args 1) ≠ 0 then rv "KeyAlreadyRevoked" S
     else if S.get (21, args 1, 0) ≠ 0 then rv "InvalidSignatureType" S
     else if ¬ args 2 ≤ 3 then rv "InvalidSignatureType" S
     else postRun S K)

/-- The witness check, then K. -/
def wRun (S : Ledger.Store) (args : Nat → Nat) (K : Ledger.Outcome × Ledger.Store) : Ledger.Outcome × Ledger.Store :=
  if S.get (16, args 0, args 5) ≠ 0 then rv "KeyAuthorizationWitnessAlreadyBurned" S else K

/-- The store after the five writes. -/
def tailS (S : Ledger.Store) (args : Nat → Nat) : Ledger.Store :=
  ((((S.set (5, args 0, args 1) (args 2)).set (6, args 0, args 1) (args 3)).set (7, args 0, args 1)
    (if args 4 ≠ 0 then 1 else 0)).set (8, args 0, args 1) 0).set (9, args 0, args 1) 0

/-! The ledger's statements as rewrite steps (as Gen0/FMN/Rollback.lean's rb_ rules). -/

def ak_res (S : Ledger.Store) : Except Ledger.Stop Ledger.Ctx → Ledger.Outcome × Ledger.Store
  | .ok c => (.ok, c.store)
  | .error e => (.stop e, S)

theorem ak_res_ok (S : Ledger.Store) (c : Ledger.Ctx) : ak_res S (.ok c) = (.ok, c.store) := rfl
theorem ak_res_err (S : Ledger.Store) (e : Ledger.Stop) : ak_res S (.error e) = (.stop e, S) := rfl

theorem ak_runOp (sp : Ledger.Spec) (o : Ledger.Op) (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp sp o args arrs S =
      ak_res S (Except.bind (.ok { store := S, args, locs := fun _ => 0, arrs, writes := 0 }) (Ledger.execB sp.u128 o.body)) := by
  simp only [Ledger.runOp]
  split <;> simp_all [ak_res, Except.bind]

theorem ak_step (u : Nat → Bool) (s : Ledger.Stmt) (rest : List Ledger.Stmt) (c : Ledger.Ctx) :
    Except.bind (.ok c) (Ledger.execB u (s :: rest)) = Except.bind (Ledger.execS u s c) (Ledger.execB u rest) := by
  simp only [Except.bind, Ledger.execB]; rfl

theorem ak_stop (u : Nat → Bool) (c : Ledger.Ctx) : Except.bind (.ok c) (Ledger.execB u []) = .ok c := by
  simp only [Except.bind, Ledger.execB]

theorem ak_err (e : Ledger.Stop) (f : Ledger.Ctx → Except Ledger.Stop Ledger.Ctx) :
    Except.bind (.error e) f = .error e := rfl

theorem ak_req (u : Nat → Bool) (cs : List Ledger.Atom) (n : String) (c : Ledger.Ctx) :
    Ledger.execS u (.require cs n) c = (Ledger.evalCond c cs >>= fun ok => if ok then .ok c else .error (.revert n)) := by
  simp only [Ledger.execS]

theorem ak_asg (u : Nat → Bool) (st : Nat) (k0 k1 : Ledger.Expr) (aop : Ledger.AOp) (e : Ledger.Expr) (c : Ledger.Ctx) :
    Ledger.execS u (.assign st k0 k1 aop e) c = Ledger.assignStep u st k0 k1 aop e c := by
  simp only [Ledger.execS]

theorem ak_ite (u : Nat → Bool) (cs : List Ledger.Atom) (t f : List Ledger.Stmt) (c : Ledger.Ctx) :
    Ledger.execS u (.ite cs t f) c = (Ledger.evalCond c cs >>= fun ok =>
      if ok then Except.bind (.ok c) (Ledger.execB u t) else Except.bind (.ok c) (Ledger.execB u f)) := by
  simp only [Ledger.execS, Except.bind]

theorem ak_bind_ok' {ε α β : Type} (a : α) (f : α → Except ε β) : (Except.ok a >>= f) = f a := rfl
theorem ak_bind_err' {ε α β : Type} (e : ε) (f : α → Except ε β) : (Except.error e >>= f) = .error e := rfl

/-- The ledger's run, evaluated statement by statement. -/
syntax "ak_run" : tactic
macro_rules
  | `(tactic| ak_run) => `(tactic| simp [ak_runOp, ak_res_ok, ak_res_err, op_authorize_key, op_authorize_key_with_witness,
      ↓ak_step, ↓ak_stop, ak_err, ak_req, ak_asg, ak_ite, ak_bind_ok', ak_bind_err',
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_account_keychain, Ledger.W256, rv, tailS, *])

set_option maxHeartbeats 4000000 in
theorem run_authorize_key (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain { op_authorize_key with body := op_authorize_key.body.drop 2 } args arrs S =
      midRun S args (.ok, tailS S args) := by
  unfold midRun postRun
  repeat' split
  all_goals (try simp only [ne_eq, Decidable.not_not] at *)
  all_goals by_cases hE : args 4 = 0
  all_goals first
    | (ak_run; done)
    | (have h' := ‹args 1 = args 0›; have h'' := ‹¬ args 1 = 0›; rw [h'] at h''; ak_run)

set_option maxHeartbeats 4000000 in
theorem run_authorize_key_with_witness (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    Ledger.runOp Ledger.Specs.account_keychain
        { op_authorize_key_with_witness with body := op_authorize_key_with_witness.body.drop 2 } args arrs S =
      midRun S args (wRun S args (.ok, tailS S args)) := by
  unfold midRun postRun
  repeat' split
  all_goals (try (unfold wRun; split))
  all_goals (try simp only [ne_eq, Decidable.not_not] at *)
  all_goals by_cases hE : args 4 = 0
  all_goals first
    | (ak_run; done)
    | (have h' := ‹args 1 = args 0›; have h'' := ‹¬ args 1 = 0›; rw [h'] at h''; ak_run)

end Gen0.AK

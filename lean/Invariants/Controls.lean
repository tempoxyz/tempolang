/-
  Controls for the invariant theorems, in the spirit of mutation testing and
  non-vacuity checks: the checks the theorems rest on must refuse a broken
  spec, and the theorems' premises must be satisfiable by states in which the
  ops really run.

  Mutation controls: each takes a spec's AST, breaks one op the way a real
  bug would (drop a write, drop a require, flip a += into -=) and shows the
  decided check is false for the mutant, so the proof of the original is not
  a check that passes everything.

  Non-vacuity: concrete states where the invariant holds and the op
  completes and moves the cells the invariant is about, run by the Lean
  semantics in the kernel.
-/
import Ledger.Kept
import Ledger.Specs.tip20
import Ledger.Specs.fees
import Ledger.Specs.nonce

open Ledger Ledger.Specs

namespace Invariants.Controls

mutual
/-- Rewrite every statement (inside ifs and loops too): f drops (none) or replaces it. -/
def mapS (f : Stmt → Option Stmt) : Stmt → List Stmt
  | .ite c t e => (f (.ite c (mapB f t) (mapB f e))).toList
  | .forIn a b body => (f (.forIn a b (mapB f body))).toList
  | .walk a h n ns body => (f (.walk a h n ns (mapB f body))).toList
  | .require c n => (f (.require c n)).toList
  | .letL i e => (f (.letL i e)).toList
  | .assign st k0 k1 aop e => (f (.assign st k0 k1 aop e)).toList
def mapB (f : Stmt → Option Stmt) : List Stmt → List Stmt
  | [] => []
  | s :: r => mapS f s ++ mapB f r
end

def mutate (sp : Spec) (op : String) (f : Stmt → Option Stmt) : Spec :=
  { sp with ops := sp.ops.map fun o => if o.name == op then { o with body := mapB f o.body } else o }

/-- Drop every write of state st. -/
def dropWrite (st : Nat) : Stmt → Option Stmt
  | .assign s k0 k1 aop e => if s = st then none else some (.assign s k0 k1 aop e)
  | s => some s

/-- Drop every require that reverts with this name. -/
def dropRequire (name : String) : Stmt → Option Stmt
  | .require c n => if n == name then none else some (.require c n)
  | s => some s

/-- Turn every += of state st into -=. -/
def flipAdd (st : Nat) : Stmt → Option Stmt
  | .assign s k0 k1 .add e => if s = st then some (.assign s k0 k1 .sub e) else some (.assign s k0 k1 .add e)
  | s => some s

/-! Mutation controls: each mutant is refused. -/

/-- tip20's mint without its total_supply += amount: conservation is refused. -/
theorem refuse_mint_without_supply :
    specKeeps (mutate tip20 "mint" (dropWrite 2)) [(1, .sum 0), (-1, .scalar 2)] 0 false = false := by
  decide +kernel

/-- tip20's mint without its cap require: the supply cap is refused. -/
theorem refuse_mint_without_cap_check :
    specKeeps (mutate tip20 "mint" (dropRequire "SupplyCapExceeded")) [(1, .scalar 2), (-1, .scalar 3)] 0 true = false := by
  decide +kernel

/-- tip20's burn moving no balance: conservation is refused. -/
theorem refuse_burn_without_debit :
    specKeeps (mutate tip20 "burn" (dropWrite 0)) [(1, .sum 0), (-1, .scalar 2)] 0 false = false := by
  decide +kernel

/-- nonce.tl with its increment turned into a decrement: monotonicity is refused. -/
theorem refuse_nonce_decrement : allOps (mutate nonce "increment_nonce" (flipAdd 0)) (monoTest 0) = false := by
  decide +kernel

/-- fees.tl's distribute_fees paying out without debiting the fee manager: escrow conservation is refused. -/
theorem refuse_distribute_without_debit :
    specKeeps (mutate fees "distribute_fees" (dropWrite 11))
      [(1, .sum 3), (1, .sum 4), (1, .sum 2), (1, .sum 12), (-1, .sum 11)] 0 false = false := by
  decide +kernel

/-! Non-vacuity: the premises hold and the ops run, moving the cells. -/

def upds (s : Store) : List (Cell × Nat) → Store
  | [] => s
  | (c, v) :: r => upds (s.set c v) r

def args3 (a b c : Nat) : Nat → Nat := fun i => if i = 0 then a else if i = 1 then b else c

/-- A mint of 50 by an issuer from supply 100 under cap 1000 completes:
supply 150, the recipient's balance 50, so sum(balance) == total_supply and
total_supply <= supply_cap still hold, with something moved. -/
theorem mint_runs :
    let s := upds Store.empty [((0, 1, 0), 100), ((2, 0, 0), 100), ((3, 0, 0), 1000),
      ((6, 1, 7827939756359045106484003464028499975400280143021696036101825111661675716898), 1), ((15, 2, 0), 1)]
    let o := (tip20.op? "mint").get!
    let s' := step tip20 o (args3 1 2 50) (fun _ => []) s
    (runOp tip20 o (args3 1 2 50) (fun _ => []) s).1 = .ok ∧
      s.sum 0 = s.get (2, 0, 0) ∧ s.get (2, 0, 0) ≤ s.get (3, 0, 0) ∧
      s'.get (2, 0, 0) = 150 ∧ s'.get (0, 2, 0) = 50 ∧
      s'.sum 0 = s'.get (2, 0, 0) ∧ s'.get (2, 0, 0) ≤ s'.get (3, 0, 0) := by
  decide +kernel

/-- A mint past the cap reverts (the premise of the cap theorem is not
made true by reverting everything: in-cap mints complete, above). -/
theorem mint_over_cap_reverts :
    let s := upds Store.empty [((2, 0, 0), 100), ((3, 0, 0), 120), ((6, 1, 7827939756359045106484003464028499975400280143021696036101825111661675716898), 1), ((15, 2, 0), 1)]
    (runOp tip20 ((tip20.op? "mint").get!) (args3 1 2 50) (fun _ => []) s).1 = .stop (.revert "SupplyCapExceeded") := by
  decide +kernel

/-- increment_nonce on key 1 completes and raises the nonce from 7 to 8. -/
theorem nonce_runs :
    let s := upds Store.empty [((0, 1, 1), 7)]
    let o := (nonce.op? "increment_nonce").get!
    (runOp nonce o (args3 1 1 0) (fun _ => []) s).1 = .ok ∧ (step nonce o (args3 1 1 0) (fun _ => []) s).get (0, 1, 1) = 8 := by
  decide +kernel

/-- distribute_fees pays a validator its 5 collected fees out of the fee
manager's backing: the escrow form is unchanged while both sides move. -/
theorem distribute_runs :
    let s := upds Store.empty [((2, 9, 5), 5), ((11, 5, 0), 5), ((14, 5, 0), 1), ((17, 5, 1455346631656108466216620974473032071880281948160), 1), ((18, 5, 9), 1)]
    let o := (fees.op? "distribute_fees").get!
    let s' := step fees o (args3 9 5 0) (fun _ => []) s
    (runOp fees o (args3 9 5 0) (fun _ => []) s).1 = .ok ∧ s'.get (2, 9, 5) = 0 ∧ s'.get (11, 5, 0) = 0 ∧
      s'.get (10, 5, 9) = 5 := by
  decide +kernel

end Invariants.Controls

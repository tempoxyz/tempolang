/-
  The headline invariants in plain terms, each over every op of its spec, on
  every argument (reverts and faults leave the state as it was):

  - TIP-20 supply conservation: every tip20.tl op changes sum(balance) and
    total_supply by the same amount, from any state (so sum(balance) ==
    total_supply, once true, stays true: TEMPO-TIP20-BALANCE-SUM).
  - TIP-20 supply cap: total_supply <= supply_cap is kept (TEMPO-TIP20-SUPPLY-CAP).
  - Fee manager escrow conservation: every fees.tl op changes the fee manager's
    backing (sum(fm_balance)) by exactly what it changes the reserves, the
    collected fees and the escrowed fees by, from any state; and token supply
    is conserved across holders and the fee manager (TEMPO-FEE5, summed over tokens).
  - Nonce monotonicity: no nonce.tl op lowers any 2D nonce, and no tip20.tl op
    lowers a permit nonce (Invariants/nonce.lean, Invariants/tip20.lean).
-/
import Ledger.Kept
import Ledger.Specs.tip20
import Ledger.Specs.fees

open Ledger Ledger.Specs

namespace Invariants

theorem tip20_supply_conservation :
    tip20.stateIdx "balance" = 0 ∧ tip20.stateIdx "total_supply" = 2 ∧
    ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((step tip20 o args arrs s).sum 0 : Int) - (step tip20 o args arrs s).get (2, 0, 0) =
        (s.sum 0 : Int) - s.get (2, 0, 0) := by
  refine ⟨by decide +kernel, by decide +kernel, fun o ho args arrs s => ?_⟩
  have := kept_lin_eq tip20 [(1, .sum 0), (-1, .scalar 2)] (by decide +kernel) o ho args arrs s
  simp only [linVal, LItem.val] at this
  omega

theorem tip20_supply_cap :
    tip20.stateIdx "total_supply" = 2 ∧ tip20.stateIdx "supply_cap" = 3 ∧
    Kept tip20 (fun s => s.get (2, 0, 0) ≤ s.get (3, 0, 0)) := by
  refine ⟨by decide +kernel, by decide +kernel, fun o ho args arrs s hs => ?_⟩
  have := kept_lin_le tip20 [(1, .scalar 2), (-1, .scalar 3)] 0 (by decide +kernel) o ho args arrs s
    (by simp only [linVal, LItem.val]; omega)
  simp only [linVal, LItem.val] at this
  omega

theorem fees_escrow_conservation :
    fees.stateIdx "reserve_user" = 3 ∧ fees.stateIdx "reserve_validator" = 4 ∧
    fees.stateIdx "collected_fees" = 2 ∧ fees.stateIdx "fee_escrow" = 12 ∧ fees.stateIdx "fm_balance" = 11 ∧
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      let s' := step fees o args arrs s
      ((s'.sum 3 + s'.sum 4 + s'.sum 2 + s'.sum 12 : Nat) : Int) - s'.sum 11 =
        ((s.sum 3 + s.sum 4 + s.sum 2 + s.sum 12 : Nat) : Int) - s.sum 11 := by
  refine ⟨by decide +kernel, by decide +kernel, by decide +kernel, by decide +kernel, by decide +kernel,
    fun o ho args arrs s => ?_⟩
  have := kept_lin_eq fees [(1, .sum 3), (1, .sum 4), (1, .sum 2), (1, .sum 12), (-1, .sum 11)]
    (by decide +kernel) o ho args arrs s
  simp only [linVal, LItem.val] at this
  simp only
  omega

theorem fees_token_conservation :
    fees.stateIdx "balance" = 10 ∧ fees.stateIdx "fm_balance" = 11 ∧ fees.stateIdx "token_supply" = 13 ∧
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      let s' := step fees o args arrs s
      ((s'.sum 10 + s'.sum 11 : Nat) : Int) - s'.get (13, 0, 0) = ((s.sum 10 + s.sum 11 : Nat) : Int) - s.get (13, 0, 0) := by
  refine ⟨by decide +kernel, by decide +kernel, by decide +kernel, fun o ho args arrs s => ?_⟩
  have := kept_lin_eq fees [(1, .sum 10), (1, .sum 11), (-1, .scalar 13)] (by decide +kernel) o ho args arrs s
  simp only [linVal, LItem.val] at this
  simp only
  omega

end Invariants

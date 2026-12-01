/-
  Reserve bounds: pool reserves are u128 in the reference (Pool packs both
  into one slot). Over the Lean semantics of examples/fees.tl and
  examples/precompiles/fee_manager_node.tl, decided by the cell-bound
  checker (Invariants/Fees/Bounds.lean).

  - fee_manager_node.tl: its stated keyed invariants pool_user_u128[k] and
    pool_validator_u128[k] (pool_user[k], pool_validator[k] <= max_u128)
    are kept by every op.
  - fees.tl: reserve_validator[u][v] <= max_u128 is kept by every op, the
    bound fees.tl leaves unstated ("stating it makes the checker lose the
    overflow proof of collect_fee_post_tx"). reserve_user's bound is not
    proved here: collect_fee_post_tx's two-hop path writes
    reserve_user[fee][hop] before reserve_user[hop][validator], and the
    checker forgets every cached cell of a state it writes, so the second
    write's require no longer describes the cell (the two cells differ,
    since fee != validator on that path; tlc proves that path's step
    invariant reserve_user_u128).
-/
import Invariants.Fees.Bounds
import Ledger.Kept
import Ledger.Specs.fees
import Ledger.Specs.fee_manager_node

open Ledger Ledger.Specs

namespace Invariants.Fees

/-- max_u128. -/
def MAX_U128 : Nat := 2 ^ 128 - 1

theorem fee_manager_node_states :
    fee_manager_node.stateIdx "pool_user" = 3 ∧ fee_manager_node.stateIdx "pool_validator" = 4 ∧
    fee_manager_node.stateIdx "total_supply" = 5 ∧ fee_manager_node.stateIdx "liquidity_balances" = 6 := by
  decide +kernel

/-- fee_manager_node.tl invariants pool_user_u128[k] and pool_validator_u128[k]
(TEMPO-AMM30's reserve range), every cell: kept by every op. -/
theorem fee_manager_node_pool_u128 :
    Kept fee_manager_node (fun s => ∀ k b, s.get (3, k, b) ≤ MAX_U128 ∧ s.get (4, k, b) ≤ MAX_U128) := by
  intro o ho args arrs s hs
  have h := kept_bounds fee_manager_node [(3, MAX_U128), (4, MAX_U128)] (by decide +kernel) o ho args arrs s
    (fun p hp a b => by
      simp only [List.mem_cons, List.not_mem_nil, or_false] at hp
      rcases hp with rfl | rfl
      · exact (hs a b).1
      · exact (hs a b).2)
  intro k b
  exact ⟨h (3, MAX_U128) (by simp) k b, h (4, MAX_U128) (by simp) k b⟩

/-- fees.tl: every validator-token reserve stays within u128, kept by every op. -/
theorem fees_reserve_validator_u128 :
    Kept fees (fun s => ∀ u v, s.get (4, u, v) ≤ MAX_U128) := by
  intro o ho args arrs s hs
  have h := kept_bounds fees [(4, MAX_U128)] (by decide +kernel) o ho args arrs s
    (fun p hp a b => by
      simp only [List.mem_cons, List.not_mem_nil, or_false] at hp
      subst hp; exact hs a b)
  exact fun u v => h (4, MAX_U128) (by simp) u v

end Invariants.Fees

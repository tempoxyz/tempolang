/-
  TEMPO-AMM14 per pool on examples/precompiles/fee_manager_node.tl, without
  the MIN_LIQUIDITY margin: its stated lp invariant sums over pools
  (Invariants.fee_manager_node_lp); here, for every pool id p at once, no
  op raises Σ_h liquidity_balances[p][h] - total_supply[p], so LP tokens
  held never exceed a pool's supply. Decided by the keyed checker
  (Invariants/Fees/KeyLin.lean).
-/
import Invariants.Fees.KeyLin
import Ledger.Kept
import Ledger.Specs.fee_manager_node

open Ledger Ledger.Specs

namespace Invariants.Fees

def nodeLpK : KLin := [(1, ⟨6, 0, none⟩), (-1, ⟨5, 0, none⟩)]

theorem fee_manager_node_lp_per_pool :
    ∀ o ∈ fee_manager_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (p : Nat),
      ((step fee_manager_node o args arrs s).keySum ⟨6, 0, none⟩ p : Int) -
          (step fee_manager_node o args arrs s).keySum ⟨5, 0, none⟩ p ≤
        (s.keySum ⟨6, 0, none⟩ p : Int) - s.keySum ⟨5, 0, none⟩ p := by
  intro o ho args arrs s p
  have h := kept_klin fee_manager_node nodeLpK .le none (by decide +kernel) o ho args arrs s (exOk_none _) p
  simp only [KMode.rel, klinVal, nodeLpK] at h; omega

theorem fee_manager_node_lp_per_pool_kept :
    Kept fee_manager_node (fun s => ∀ p, s.keySum ⟨6, 0, none⟩ p ≤ s.keySum ⟨5, 0, none⟩ p) := by
  intro o ho args arrs s hs p
  have := fee_manager_node_lp_per_pool o ho args arrs s p
  have := hs p
  omega

end Invariants.Fees

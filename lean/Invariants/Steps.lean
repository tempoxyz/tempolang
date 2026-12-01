/-
  Step invariants of scalar counters (old(x) <= x, x <= old(x)) whose writes
  are not all += or -=: the linear checker shows, on every path of every op,
  that the write does not lower (raise) the cell, from the path's facts.
  Specs bound by sha256 as in the other files.
-/
import Ledger.Kept
import Ledger.Specs.receive_policy_guard
import Ledger.Specs.stablecoin_dex_node
import Ledger.Specs.validator_config_v2_node

open Ledger Ledger.Specs

namespace Invariants

/-- receive_policy_guard.tl step invariant nonce_mono (old(nonce) <= nonce):
the receipt nonce never goes back (set to 2 only while below 2). -/
theorem receive_policy_guard_nonce_mono : receive_policy_guard.stateIdx "nonce" = 0 ∧
    ∀ o ∈ receive_policy_guard.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (0, 0, 0) ≤ (step receive_policy_guard o args arrs s).get (0, 0, 0) := by
  refine ⟨by decide +kernel, fun o ho args arrs s => ?_⟩
  have := kept_up receive_policy_guard [(1, .scalar 0)] (by decide +kernel) o ho args arrs s
  simp only [linVal, LItem.val] at this; omega

/-- stablecoin_dex_node.tl step invariant books_mono (old(book_keys_len) <= book_keys_len). -/
theorem stablecoin_dex_node_books_mono : stablecoin_dex_node.stateIdx "book_keys_len" = 5 ∧
    ∀ o ∈ stablecoin_dex_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (5, 0, 0) ≤ (step stablecoin_dex_node o args arrs s).get (5, 0, 0) := by
  refine ⟨by decide +kernel, fun o ho args arrs s => ?_⟩
  have := kept_up stablecoin_dex_node [(1, .scalar 5)] (by decide +kernel) o ho args arrs s
  simp only [linVal, LItem.val] at this; omega

/-- validator_config_v2_node.tl step invariant active_down (active_count <= old(active_count)). -/
theorem validator_config_v2_node_active_down : validator_config_v2_node.stateIdx "active_count" = 20 ∧
    ∀ o ∈ validator_config_v2_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      (step validator_config_v2_node o args arrs s).get (20, 0, 0) ≤ s.get (20, 0, 0) := by
  refine ⟨by decide +kernel, fun o ho args arrs s => ?_⟩
  have := kept_up validator_config_v2_node [(-1, .scalar 20)] (by decide +kernel) o ho args arrs s
  simp only [linVal, LItem.val] at this; omega

/-- validator_config_v2_node.tl step invariant count_mono (old(validator_count) <= validator_count). -/
theorem validator_config_v2_node_count_mono : validator_config_v2_node.stateIdx "validator_count" = 5 ∧
    ∀ o ∈ validator_config_v2_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (5, 0, 0) ≤ (step validator_config_v2_node o args arrs s).get (5, 0, 0) := by
  refine ⟨by decide +kernel, fun o ho args arrs s => ?_⟩
  have := kept_up validator_config_v2_node [(1, .scalar 5)] (by decide +kernel) o ho args arrs s
  simp only [linVal, LItem.val] at this; omega

end Invariants

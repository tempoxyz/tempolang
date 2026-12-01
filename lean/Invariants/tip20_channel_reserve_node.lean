/-
  Invariants of tip20_channel_reserve_node.tl proved over the Lean semantics of its ops
  (Ledger.Specs.tip20_channel_reserve_node, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.tip20_channel_reserve_node.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.tip20_channel_reserve_node

open Ledger Ledger.Specs

namespace Invariants

/-- tip20_channel_reserve_node.tl step invariant settled_kept: node ops keep channel records; no op changes any cell of ch_settled. -/
theorem tip20_channel_reserve_node_settled_kept : tip20_channel_reserve_node.stateIdx "ch_settled" = 0 ∧
    ∀ o ∈ tip20_channel_reserve_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20_channel_reserve_node o args arrs s).get (0, a, b) = s.get (0, a, b) :=
  ⟨by decide +kernel, kept_cells tip20_channel_reserve_node 0 (by decide +kernel) (by decide +kernel)⟩

/-- tip20_channel_reserve_node.tl step invariant deposit_kept: node ops keep channel records; no op changes any cell of ch_deposit. -/
theorem tip20_channel_reserve_node_deposit_kept : tip20_channel_reserve_node.stateIdx "ch_deposit" = 1 ∧
    ∀ o ∈ tip20_channel_reserve_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20_channel_reserve_node o args arrs s).get (1, a, b) = s.get (1, a, b) :=
  ⟨by decide +kernel, kept_cells tip20_channel_reserve_node 1 (by decide +kernel) (by decide +kernel)⟩

/-- tip20_channel_reserve_node.tl step invariant close_at_kept: node ops keep channel records; no op changes any cell of ch_close_at. -/
theorem tip20_channel_reserve_node_close_at_kept : tip20_channel_reserve_node.stateIdx "ch_close_at" = 2 ∧
    ∀ o ∈ tip20_channel_reserve_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20_channel_reserve_node o args arrs s).get (2, a, b) = s.get (2, a, b) :=
  ⟨by decide +kernel, kept_cells tip20_channel_reserve_node 2 (by decide +kernel) (by decide +kernel)⟩

/-- tip20_channel_reserve_node.tl step invariant credits_kept: node ops keep channel credits; no op changes any cell of channel_storage_credits. -/
theorem tip20_channel_reserve_node_credits_kept : tip20_channel_reserve_node.stateIdx "channel_storage_credits" = 3 ∧
    ∀ o ∈ tip20_channel_reserve_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20_channel_reserve_node o args arrs s).get (3, a, b) = s.get (3, a, b) :=
  ⟨by decide +kernel, kept_cells tip20_channel_reserve_node 3 (by decide +kernel) (by decide +kernel)⟩

end Invariants

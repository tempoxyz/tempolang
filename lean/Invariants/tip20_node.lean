/-
  Invariants of tip20_node.tl proved over the Lean semantics of its ops
  (Ledger.Specs.tip20_node, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.tip20_node.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.tip20_node

open Ledger Ledger.Specs

namespace Invariants

/-- tip20_node.tl invariant cap_bound, as tlc run checks it: TEMPO-TIP20-SUPPLY-CAP (the cap's own bound). -/
theorem tip20_node_cap_bound : Kept tip20_node (fun s => (tip20_node.inv "cap_bound").holds s = true) :=
  kept_inv tip20_node "cap_bound" (by decide +kernel)

/-- tip20_node.tl invariant supply_bound, as tlc run checks it: TEMPO-TIP20-SUPPLY-CAP. -/
theorem tip20_node_supply_bound : Kept tip20_node (fun s => (tip20_node.inv "supply_bound").holds s = true) :=
  kept_inv tip20_node "supply_bound" (by decide +kernel)

/-- tip20_node.tl invariant conserve, as tlc run checks it: TEMPO-TIP20-BALANCE-SUM. -/
theorem tip20_node_conserve : Kept tip20_node (fun s => (tip20_node.inv "conserve").holds s = true) :=
  kept_inv tip20_node "conserve" (by decide +kernel)

/-- tip20_node.tl step invariant supply_kept: the node module's ops never move supply (tip20_core's do); no op changes any cell of total_supply. -/
theorem tip20_node_supply_kept : tip20_node.stateIdx "total_supply" = 4 ∧
    ∀ o ∈ tip20_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20_node o args arrs s).get (4, a, b) = s.get (4, a, b) :=
  ⟨by decide +kernel, kept_cells tip20_node 4 (by decide +kernel) (by decide +kernel)⟩

/-- tip20_node.tl step invariant balance_kept: the node module's ops never move balances; no op changes any cell of balances. -/
theorem tip20_node_balance_kept : tip20_node.stateIdx "balances" = 5 ∧
    ∀ o ∈ tip20_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20_node o args arrs s).get (5, a, b) = s.get (5, a, b) :=
  ⟨by decide +kernel, kept_cells tip20_node 5 (by decide +kernel) (by decide +kernel)⟩

end Invariants

/-
  Invariants of fee_manager_node.tl proved over the Lean semantics of its ops
  (Ledger.Specs.fee_manager_node, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.fee_manager_node.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.fee_manager_node

open Ledger Ledger.Specs

namespace Invariants

/-- fee_manager_node.tl invariant lp, as tlc run checks it: TEMPO-AMM14 (summed over pools, without the MIN_LIQUIDITY margin). -/
theorem fee_manager_node_lp : Kept fee_manager_node (fun s => (fee_manager_node.inv "lp").holds s = true) :=
  kept_inv fee_manager_node "lp" (by decide +kernel)

end Invariants

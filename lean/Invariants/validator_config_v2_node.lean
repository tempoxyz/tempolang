/-
  Invariants of validator_config_v2_node.tl proved over the Lean semantics of its ops
  (Ledger.Specs.validator_config_v2_node, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.validator_config_v2_node.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.validator_config_v2_node

open Ledger Ledger.Specs

namespace Invariants

/-- validator_config_v2_node.tl invariant validator_count_u32, as tlc run checks it: validator count fits u32. -/
theorem validator_config_v2_node_validator_count_u32 : Kept validator_config_v2_node (fun s => (validator_config_v2_node.inv "validator_count_u32").holds s = true) :=
  kept_inv validator_config_v2_node "validator_count_u32" (by decide +kernel)

end Invariants

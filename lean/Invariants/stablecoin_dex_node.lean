/-
  Invariants of stablecoin_dex_node.tl proved over the Lean semantics of its ops
  (Ledger.Specs.stablecoin_dex_node, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.stablecoin_dex_node.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.stablecoin_dex_node

open Ledger Ledger.Specs

namespace Invariants

/-- stablecoin_dex_node.tl invariant books_bound, as tlc run checks it: book count fits u32. -/
theorem stablecoin_dex_node_books_bound : Kept stablecoin_dex_node (fun s => (stablecoin_dex_node.inv "books_bound").holds s = true) :=
  kept_inv stablecoin_dex_node "books_bound" (by decide +kernel)

end Invariants

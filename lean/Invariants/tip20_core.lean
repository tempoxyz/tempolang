/-
  Invariants of tip20_core.tl proved over the Lean semantics of its ops
  (Ledger.Specs.tip20_core, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.tip20_core.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.tip20_core

open Ledger Ledger.Specs

namespace Invariants

/-- tip20_core.tl invariant cap_bound, as tlc run checks it: TEMPO-TIP20-SUPPLY-CAP (the cap's own bound). -/
theorem tip20_core_cap_bound : Kept tip20_core (fun s => (tip20_core.inv "cap_bound").holds s = true) :=
  kept_inv tip20_core "cap_bound" (by decide +kernel)

/-- tip20_core.tl invariant supply_bound, as tlc run checks it: TEMPO-TIP20-SUPPLY-CAP. -/
theorem tip20_core_supply_bound : Kept tip20_core (fun s => (tip20_core.inv "supply_bound").holds s = true) :=
  kept_inv tip20_core "supply_bound" (by decide +kernel)

/-- tip20_core.tl invariant conserve, as tlc run checks it: TEMPO-TIP20-BALANCE-SUM. -/
theorem tip20_core_conserve : Kept tip20_core (fun s => (tip20_core.inv "conserve").holds s = true) :=
  kept_inv tip20_core "conserve" (by decide +kernel)

end Invariants

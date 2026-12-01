/-
  Invariants of tip20_channel_reserve.tl proved over the Lean semantics of its ops
  (Ledger.Specs.tip20_channel_reserve, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.tip20_channel_reserve.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.tip20_channel_reserve

open Ledger Ledger.Specs

namespace Invariants

/-- tip20_channel_reserve.tl invariant cap_bound, as tlc run checks it: held plus reserve fit u128. -/
theorem tip20_channel_reserve_cap_bound : Kept tip20_channel_reserve (fun s => (tip20_channel_reserve.inv "cap_bound").holds s = true) :=
  kept_inv tip20_channel_reserve "cap_bound" (by decide +kernel)

/-- tip20_channel_reserve.tl invariant holders, as tlc run checks it: channel holders' balances equal held. -/
theorem tip20_channel_reserve_holders : Kept tip20_channel_reserve (fun s => (tip20_channel_reserve.inv "holders").holds s = true) :=
  kept_inv tip20_channel_reserve "holders" (by decide +kernel)

/-- tip20_channel_reserve.tl invariant reserved, as tlc run checks it: channel escrows equal the reserve balance. -/
theorem tip20_channel_reserve_reserved : Kept tip20_channel_reserve (fun s => (tip20_channel_reserve.inv "reserved").holds s = true) :=
  kept_inv tip20_channel_reserve "reserved" (by decide +kernel)

end Invariants

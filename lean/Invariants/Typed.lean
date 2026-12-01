/-
  Bounds that follow from a parameter's type: kept by every op on every
  argument that fits its parameters' types (KeptT, Ledger/Typed.lean), as
  the node's decoding and tlc run's driver guarantee. Specs bound by sha256
  as in the other files (scripts/ledger-specs.sh --check).
-/
import Ledger.Typed
import Ledger.Specs.tip20
import Ledger.Specs.current_committee
import Ledger.Specs.validator_config

open Ledger Ledger.Specs

namespace Invariants

/-- tip20.tl invariant policy_bound (transfer_policy_id <= 2^64 - 1): the id
change_transfer_policy_id stores is its u64 parameter. -/
theorem tip20_policy_bound : KeptT tip20 (fun s => (tip20.inv "policy_bound").holds s = true) :=
  kept_invT tip20 "policy_bound" (by decide +kernel)

/-- current_committee.tl invariant epoch_bound (epoch <= 2^64 - 1). -/
theorem current_committee_epoch_bound :
    KeptT current_committee (fun s => (current_committee.inv "epoch_bound").holds s = true) :=
  kept_invT current_committee "epoch_bound" (by decide +kernel)

/-- validator_config.tl invariant epoch_bound (next_dkg_ceremony <= 2^64 - 1). -/
theorem validator_config_epoch_bound :
    KeptT validator_config (fun s => (validator_config.inv "epoch_bound").holds s = true) :=
  kept_invT validator_config "epoch_bound" (by decide +kernel)

end Invariants

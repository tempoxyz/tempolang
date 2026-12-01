/-
  Invariants of receive_policy_guard.tl proved over the Lean semantics of its ops
  (Ledger.Specs.receive_policy_guard, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.receive_policy_guard.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.receive_policy_guard

open Ledger Ledger.Specs

namespace Invariants

/-- receive_policy_guard.tl invariant nonce_bound, as tlc run checks it: receipt nonce fits u64. -/
theorem receive_policy_guard_nonce_bound : Kept receive_policy_guard (fun s => (receive_policy_guard.inv "nonce_bound").holds s = true) :=
  kept_inv receive_policy_guard "nonce_bound" (by decide +kernel)

/-- receive_policy_guard.tl invariant solvent, as tlc run checks it: sum(balances) == escrowed: receipts' balances equal the escrowed total. -/
theorem receive_policy_guard_solvent : Kept receive_policy_guard (fun s => (receive_policy_guard.inv "solvent").holds s = true) :=
  kept_inv receive_policy_guard "solvent" (by decide +kernel)

end Invariants

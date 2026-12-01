/-
  Invariants of validator_config.tl proved over the Lean semantics of its ops
  (Ledger.Specs.validator_config, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.validator_config.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.validator_config

open Ledger Ledger.Specs

namespace Invariants

/-- validator_config.tl invariant count_bound, as tlc run checks it: validator count fits u64. -/
theorem validator_config_count_bound : Kept validator_config (fun s => (validator_config.inv "count_bound").holds s = true) :=
  kept_inv validator_config "count_bound" (by decide +kernel)

/-- validator_config.tl step invariant count_mono: validators are only added; no op lowers any cell of validator_count. -/
theorem validator_config_count_mono : validator_config.stateIdx "validator_count" = 2 ∧
    ∀ o ∈ validator_config.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (2, a, b) ≤ (step validator_config o args arrs s).get (2, a, b) :=
  ⟨by decide +kernel, kept_mono validator_config 2 (by decide +kernel)⟩

end Invariants

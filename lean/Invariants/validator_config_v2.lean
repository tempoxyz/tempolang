/-
  Invariants of validator_config_v2.tl proved over the Lean semantics of its ops
  (Ledger.Specs.validator_config_v2, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.validator_config_v2.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.validator_config_v2

open Ledger Ledger.Specs

namespace Invariants

/-- validator_config_v2.tl invariant active_slots, as tlc run checks it: active count equals live validators. -/
theorem validator_config_v2_active_slots : Kept validator_config_v2 (fun s => (validator_config_v2.inv "active_slots").holds s = true) :=
  kept_inv validator_config_v2 "active_slots" (by decide +kernel)

/-- validator_config_v2.tl invariant active_bound, as tlc run checks it: active <= total validators. -/
theorem validator_config_v2_active_bound : Kept validator_config_v2 (fun s => (validator_config_v2.inv "active_bound").holds s = true) :=
  kept_inv validator_config_v2 "active_bound" (by decide +kernel)

/-- validator_config_v2.tl invariant count_bound, as tlc run checks it: validator count fits u64. -/
theorem validator_config_v2_count_bound : Kept validator_config_v2 (fun s => (validator_config_v2.inv "count_bound").holds s = true) :=
  kept_inv validator_config_v2 "count_bound" (by decide +kernel)

/-- validator_config_v2.tl step invariant count_mono: validators are only added; no op lowers any cell of validator_count. -/
theorem validator_config_v2_count_mono : validator_config_v2.stateIdx "validator_count" = 2 ∧
    ∀ o ∈ validator_config_v2.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (2, a, b) ≤ (step validator_config_v2 o args arrs s).get (2, a, b) :=
  ⟨by decide +kernel, kept_mono validator_config_v2 2 (by decide +kernel)⟩

/-- validator_config_v2.tl step invariant init_once: initialised stays initialised; a cell of is_init that is true stays true. -/
theorem validator_config_v2_init_once : validator_config_v2.stateIdx "is_init" = 1 ∧
    ∀ o ∈ validator_config_v2.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (1, a, b) = 1 → (step validator_config_v2 o args arrs s).get (1, a, b) = 1 :=
  ⟨by decide +kernel, kept_once validator_config_v2 1 1 (by decide +kernel)⟩

end Invariants

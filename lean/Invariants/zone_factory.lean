/-
  Invariants of zone_factory.tl proved over the Lean semantics of its ops
  (Ledger.Specs.zone_factory, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.zone_factory.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.zone_factory

open Ledger Ledger.Specs

namespace Invariants

/-- zone_factory.tl invariant zone_id_bound, as tlc run checks it: zone ids fit u32. -/
theorem zone_factory_zone_id_bound : Kept zone_factory (fun s => (zone_factory.inv "zone_id_bound").holds s = true) :=
  kept_inv zone_factory "zone_id_bound" (by decide +kernel)

/-- zone_factory.tl step invariant zone_id_mono: zone ids only go up; no op lowers next_zone_id. -/
theorem zone_factory_zone_id_mono : zone_factory.stateIdx "next_zone_id" = 1 ∧
    ∀ o ∈ zone_factory.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (1, a, b) ≤ (step zone_factory o args arrs s).get (1, a, b) :=
  ⟨by decide +kernel, kept_mono zone_factory 1 (by decide +kernel)⟩

end Invariants

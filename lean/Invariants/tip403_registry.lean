/-
  Invariants of tip403_registry.tl proved over the Lean semantics of its ops
  (Ledger.Specs.tip403_registry, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.tip403_registry.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.tip403_registry

open Ledger Ledger.Specs

namespace Invariants

/-- tip403_registry.tl step invariant binding_once: a token's policy binding stays set; a cell of binding_is_set that is true stays true. -/
theorem tip403_registry_binding_once : tip403_registry.stateIdx "binding_is_set" = 15 ∧
    ∀ o ∈ tip403_registry.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (15, a, b) = 1 → (step tip403_registry o args arrs s).get (15, a, b) = 1 :=
  ⟨by decide +kernel, kept_once tip403_registry 15 1 (by decide +kernel)⟩

end Invariants

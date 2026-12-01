/-
  Invariants of tip20_factory.tl proved over the Lean semantics of its ops
  (Ledger.Specs.tip20_factory, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.tip20_factory.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.tip20_factory

open Ledger Ledger.Specs

namespace Invariants

/-- tip20_factory.tl step invariant tip20_once: a deployed token stays a token; a cell of is_tip20 that is true stays true. -/
theorem tip20_factory_tip20_once : tip20_factory.stateIdx "is_tip20" = 0 ∧
    ∀ o ∈ tip20_factory.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (0, a, b) = 1 → (step tip20_factory o args arrs s).get (0, a, b) = 1 :=
  ⟨by decide +kernel, kept_once tip20_factory 0 1 (by decide +kernel)⟩

end Invariants

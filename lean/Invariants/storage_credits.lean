/-
  Invariants of storage_credits.tl proved over the Lean semantics of its ops
  (Ledger.Specs.storage_credits, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.storage_credits.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.storage_credits

open Ledger Ledger.Specs

namespace Invariants

/-- storage_credits.tl step invariant pending_mono: pending refunds never fall; no op lowers any cell of pending_refunds. -/
theorem storage_credits_pending_mono : storage_credits.stateIdx "pending_refunds" = 3 ∧
    ∀ o ∈ storage_credits.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (3, a, b) ≤ (step storage_credits o args arrs s).get (3, a, b) :=
  ⟨by decide +kernel, kept_mono storage_credits 3 (by decide +kernel)⟩

end Invariants

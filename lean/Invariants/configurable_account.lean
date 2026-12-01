/-
  Invariants of configurable_account.tl proved over the Lean semantics of its ops
  (Ledger.Specs.configurable_account, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.configurable_account.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.configurable_account

open Ledger Ledger.Specs

namespace Invariants

/-- configurable_account.tl step invariant configurable_once: TEMPO-ACCOUNT-COMMITMENT-KEPT; a cell of configurable that is true stays true. -/
theorem configurable_account_configurable_once : configurable_account.stateIdx "configurable" = 0 ∧
    ∀ o ∈ configurable_account.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (0, a, b) = 1 → (step configurable_account o args arrs s).get (0, a, b) = 1 :=
  ⟨by decide +kernel, kept_once configurable_account 0 1 (by decide +kernel)⟩

end Invariants

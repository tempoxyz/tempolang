/-
  Invariants of account_keychain.tl proved over the Lean semantics of its ops
  (Ledger.Specs.account_keychain, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.account_keychain.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.account_keychain

open Ledger Ledger.Specs

namespace Invariants

/-- account_keychain.tl step invariant witness_burned: a burned witness stays burned; a cell of witnesses that is true stays true. -/
theorem account_keychain_witness_burned : account_keychain.stateIdx "witnesses" = 16 ∧
    ∀ o ∈ account_keychain.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (16, a, b) = 1 → (step account_keychain o args arrs s).get (16, a, b) = 1 :=
  ⟨by decide +kernel, kept_once account_keychain 16 1 (by decide +kernel)⟩

end Invariants

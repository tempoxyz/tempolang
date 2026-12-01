/-
  Invariants of nonce.tl proved over the Lean semantics of its ops
  (Ledger.Specs.nonce, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.nonce.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.nonce

open Ledger Ledger.Specs

namespace Invariants

/-- nonce.tl invariant ptr_bound, as tlc run checks it: expiring-nonce ring pointer bound. -/
theorem nonce_ptr_bound : Kept nonce (fun s => (nonce.inv "ptr_bound").holds s = true) :=
  kept_inv nonce "ptr_bound" (by decide +kernel)

/-- nonce.tl step invariant nonce_mono: 2D nonces never decrease (no replay); no op lowers any cell of nonces. -/
theorem nonce_nonce_mono : nonce.stateIdx "nonces" = 0 ∧
    ∀ o ∈ nonce.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (0, a, b) ≤ (step nonce o args arrs s).get (0, a, b) :=
  ⟨by decide +kernel, kept_mono nonce 0 (by decide +kernel)⟩

end Invariants

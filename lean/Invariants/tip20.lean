/-
  Invariants of tip20.tl proved over the Lean semantics of its ops
  (Ledger.Specs.tip20, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.tip20.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.tip20

open Ledger Ledger.Specs

namespace Invariants

/-- tip20.tl invariant cap_bound, as tlc run checks it: TEMPO-TIP20-SUPPLY-CAP (the cap's own bound). -/
theorem tip20_cap_bound : Kept tip20 (fun s => (tip20.inv "cap_bound").holds s = true) :=
  kept_inv tip20 "cap_bound" (by decide +kernel)

/-- tip20.tl invariant supply_bound, as tlc run checks it: TEMPO-TIP20-SUPPLY-CAP. -/
theorem tip20_supply_bound : Kept tip20 (fun s => (tip20.inv "supply_bound").holds s = true) :=
  kept_inv tip20 "supply_bound" (by decide +kernel)

/-- tip20.tl invariant conserve, as tlc run checks it: TEMPO-TIP20-BALANCE-SUM (== over every holder, stronger than the Rust <= over observed ones). -/
theorem tip20_conserve : Kept tip20 (fun s => (tip20.inv "conserve").holds s = true) :=
  kept_inv tip20 "conserve" (by decide +kernel)

/-- tip20.tl step invariant nonce_mono: permit nonces never decrease; no op lowers any cell of permit_nonces. -/
theorem tip20_nonce_mono : tip20.stateIdx "permit_nonces" = 8 ∧
    ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (8, a, b) ≤ (step tip20 o args arrs s).get (8, a, b) :=
  ⟨by decide +kernel, kept_mono tip20 8 (by decide +kernel)⟩

/-- tip20.tl: frozen reward balances only fall (claim_rewards); no op raises any cell of reward_balance. -/
theorem tip20_reward_balance_anti : tip20.stateIdx "reward_balance" = 12 ∧
    ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20 o args arrs s).get (12, a, b) ≤ s.get (12, a, b) :=
  ⟨by decide +kernel, kept_anti tip20 12 (by decide +kernel)⟩

end Invariants

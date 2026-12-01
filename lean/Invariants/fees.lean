/-
  Invariants of fees.tl proved over the Lean semantics of its ops
  (Ledger.Specs.fees, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.fees.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.fees

open Ledger Ledger.Specs

namespace Invariants

/-- fees.tl invariant moves, as tlc run checks it: TEMPO-FEE5 (token conservation: holders plus the fee manager's backing equal supply). -/
theorem fees_moves : Kept fees (fun s => (fees.inv "moves").holds s = true) :=
  kept_inv fees "moves" (by decide +kernel)

/-- fees.tl invariant solvent, as tlc run checks it: TEMPO-FEE5 (summed over tokens, as an equality: backing equals reserves, collected fees and escrow). -/
theorem fees_solvent : Kept fees (fun s => (fees.inv "solvent").holds s = true) :=
  kept_inv fees "solvent" (by decide +kernel)

/-- fees.tl invariant lp, as tlc run checks it: TEMPO-AMM14 (summed over pools, without the MIN_LIQUIDITY margin). -/
theorem fees_lp : Kept fees (fun s => (fees.inv "lp").holds s = true) :=
  kept_inv fees "lp" (by decide +kernel)

/-- fees.tl: no fee manager op mints or burns; no op changes any cell of token_supply. -/
theorem fees_token_supply_cells : fees.stateIdx "token_supply" = 13 ∧
    ∀ o ∈ fees.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step fees o args arrs s).get (13, a, b) = s.get (13, a, b) :=
  ⟨by decide +kernel, kept_cells fees 13 (by decide +kernel) (by decide +kernel)⟩

end Invariants

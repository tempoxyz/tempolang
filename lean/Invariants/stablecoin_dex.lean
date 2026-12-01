/-
  Invariants of stablecoin_dex.tl proved over the Lean semantics of its ops
  (Ledger.Specs.stablecoin_dex, the parser bridge's AST of the source whose sha256 is
  Ledger.Specs.stablecoin_dex.sha256; scripts/ledger-specs.sh --check binds them).
  Each theorem holds for every op of the spec, on every argument, from every
  state where its premise holds. Catalogue: lean/Invariants/CATALOGUE.md.
-/
import Ledger.Kept
import Ledger.Specs.stablecoin_dex

open Ledger Ledger.Specs

namespace Invariants

/-- stablecoin_dex.tl invariant base_internal, as tlc run checks it: TEMPO-DEX10 (internal balances equal their total). -/
theorem stablecoin_dex_base_internal : Kept stablecoin_dex (fun s => (stablecoin_dex.inv "base_internal").holds s = true) :=
  kept_inv stablecoin_dex "base_internal" (by decide +kernel)

/-- stablecoin_dex.tl invariant base_escrow, as tlc run checks it: TEMPO-DEX10 (ask escrow equals its total). -/
theorem stablecoin_dex_base_escrow : Kept stablecoin_dex (fun s => (stablecoin_dex.inv "base_escrow").holds s = true) :=
  kept_inv stablecoin_dex "base_escrow" (by decide +kernel)

/-- stablecoin_dex.tl invariant quote_internal, as tlc run checks it: TEMPO-DEX10 (internal balances equal their total). -/
theorem stablecoin_dex_quote_internal : Kept stablecoin_dex (fun s => (stablecoin_dex.inv "quote_internal").holds s = true) :=
  kept_inv stablecoin_dex "quote_internal" (by decide +kernel)

/-- stablecoin_dex.tl invariant quote_escrow, as tlc run checks it: TEMPO-DEX10 (bid escrow equals its total). -/
theorem stablecoin_dex_quote_escrow : Kept stablecoin_dex (fun s => (stablecoin_dex.inv "quote_escrow").holds s = true) :=
  kept_inv stablecoin_dex "quote_escrow" (by decide +kernel)

/-- stablecoin_dex.tl invariant seq_bound, as tlc run checks it: order sequence fits u64. -/
theorem stablecoin_dex_seq_bound : Kept stablecoin_dex (fun s => (stablecoin_dex.inv "seq_bound").holds s = true) :=
  kept_inv stablecoin_dex "seq_bound" (by decide +kernel)

/-- stablecoin_dex.tl step invariant seq_mono: order ids never go back; no op lowers any cell of order_seq. -/
theorem stablecoin_dex_seq_mono : stablecoin_dex.stateIdx "order_seq" = 11 ∧
    ∀ o ∈ stablecoin_dex.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (11, a, b) ≤ (step stablecoin_dex o args arrs s).get (11, a, b) :=
  ⟨by decide +kernel, kept_mono stablecoin_dex 11 (by decide +kernel)⟩

/-- stablecoin_dex.tl step invariant books_mono: books are only added; no op lowers any cell of book_keys_len. -/
theorem stablecoin_dex_books_mono : stablecoin_dex.stateIdx "book_keys_len" = 12 ∧
    ∀ o ∈ stablecoin_dex.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (12, a, b) ≤ (step stablecoin_dex o args arrs s).get (12, a, b) :=
  ⟨by decide +kernel, kept_mono stablecoin_dex 12 (by decide +kernel)⟩

/-- stablecoin_dex.tl invariant base_cap, as tlc run checks it: base balances plus ask escrow fit u128. -/
theorem stablecoin_dex_base_cap : Kept stablecoin_dex (fun s => (stablecoin_dex.inv "base_cap").holds s = true) :=
  kept_inv stablecoin_dex "base_cap" (by decide +kernel)

/-- stablecoin_dex.tl invariant quote_cap, as tlc run checks it: quote
balances plus bid escrow fit u128. swap_exact_out_ask debits a taker other
than the maker before it credits the maker, and a maker filling its own ask
moves no quote balance (the credit pays the debit), so every quote read the
checker meets precedes the quote writes. -/
theorem stablecoin_dex_quote_cap : Kept stablecoin_dex (fun s => (stablecoin_dex.inv "quote_cap").holds s = true) :=
  kept_inv stablecoin_dex "quote_cap" (by decide +kernel)

end Invariants

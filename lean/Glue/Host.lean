/-
  The hosts np_t20_consume calls outside the core subset (Glue/extract.sh
  stubs them), as contracts: the theorems hold for every host that meets
  them. The node's store for a token is an abstract relation Rel between
  memory and a ledger store (Ledger.Store, tip20.tl's cells) that lies
  outside the bytes O the caller relies on; Key says 32 bytes name the cell
  allowance[owner][spender] (tip20.tl's state 1).

  - np_allow_slot(k, owner20, spender20) writes the slot key of
    allowance[owner][spender] (the 20-byte addresses at owner20, spender20)
    into k, keeps the store, and changes no byte of O outside k.
  - np_sload(tok, k, v) returns a status; on Ok (0) it wrote the cell k
    names, as 32 big-endian bytes, to v, kept the store, and changed no byte
    of O outside v.
  - np_sstore(tok, k, v) returns a status; on Ok the store's cell k names
    holds the 32 big-endian bytes at v.
  - np_rev(sel) returns a status other than Ok (PcStatus.Rev).
-/
import Glue.Max
import Ledger.Store

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0

/-- tip20.tl's allowance[owner][spender] (state 1). -/
def allowCell (o sp : Nat) : Ledger.Cell := (1, o, sp)

/-- The hosts' contracts, for a caller that relies on the bytes O. -/
structure Hosts (E : Env) (O : Nat → Prop) where
  /-- The token tok's store, in memory. -/
  Rel : Word → Mem → Ledger.Store → Prop
  /-- It lies outside O. -/
  frame : ∀ t m m' S, Rel t m S → (∀ x, ¬ O x → m' x = m x) → Rel t m' S
  /-- The 32 bytes at k name allowance[o][sp]. -/
  Key : Mem → Nat → Nat → Nat → Prop
  /-- It reads only those 32 bytes. -/
  key_frame : ∀ m m' k o sp, Key m k o sp → (∀ x, k ≤ x → x < k + 32 → m' x = m x) → Key m' k o sp
  allowSlot : ∀ (σ : State) (t : Word) (S : Ledger.Store) (k o sp : Word), Rel t σ.mem S → InData E k.toNat 32 →
    σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_allow_slot" [k, o, sp]) σ (fun out τ => (∃ r, out = .ok r) ∧ ∃ m, τ = { σ with mem := m } ∧
      Rel t m S ∧ Key m k.toNat (beN σ.mem o.toNat 20) (beN σ.mem sp.toNat 20) ∧
      ∀ x, O x → (x < k.toNat ∨ k.toNat + 32 ≤ x) → m x = σ.mem x)
  sload : ∀ (σ : State) (S : Ledger.Store) (t k v : Word) (o sp : Nat), Rel t σ.mem S → Key σ.mem k.toNat o sp →
    InData E v.toNat 32 → σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_sload" [t, k, v]) σ (fun out τ => ∃ r, out = .ok r ∧ ∃ m, τ = { σ with mem := m } ∧
      (r = 0 → Rel t m S ∧ beN m v.toNat 32 = S.get (allowCell o sp) ∧
        ∀ x, O x → (x < v.toNat ∨ v.toNat + 32 ≤ x) → m x = σ.mem x))
  sstore : ∀ (σ : State) (S : Ledger.Store) (t k v : Word) (o sp : Nat), Rel t σ.mem S → Key σ.mem k.toNat o sp →
    σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_sstore" [t, k, v]) σ (fun out τ => ∃ r, out = .ok r ∧ ∃ m, τ = { σ with mem := m } ∧
      (r = 0 → Rel t m (S.set (allowCell o sp) (beN σ.mem v.toNat 32))))
  rev : ∀ (σ : State) (sel : Word), σ.depth + 1 ≤ maxDepth →
    Wp E (.call "np_rev" [sel]) σ (fun out τ => ∃ r, out = .ok r ∧ r ≠ 0 ∧ ∃ m, τ = { σ with mem := m })

end Glue

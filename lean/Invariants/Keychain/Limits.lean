/-
  account_keychain.tl's spending-limit rows: a row's max stays a u128
  (step invariant max_u128_row) for every op, argument and state, and so
  along every run. Cells as in Revoke.lean: limit_max[l][t] is (11, l, t).
-/
import Invariants.Keychain.Revoke

open Ledger Ledger.Specs Ledger.Sym Ledger.Run

namespace Invariants.Keychain

/-- max_u128. -/
abbrev MAX128 : Nat := 340282366920938463463374607431768211455

/-- Only apply_limit (7) and update_spending_limit (10) write limit_max. -/
theorem max_frame : ∀ i (h : i < account_keychain.ops.length), i ≠ 7 → i ≠ 10 →
    okB (monoTest 11) account_keychain.ops[i].body = true ∧ okB (antiTest 11) account_keychain.ops[i].body = true := by
  decide +kernel

set_option maxHeartbeats 1000000 in
theorem apply_limit_max (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (l t : Nat)
    (h : s.get (11, l, t) ≤ MAX128) : (step account_keychain account_keychain.ops[7] args arrs s).get (11, l, t) ≤ MAX128 := by
  refine step_of_wp (Q := fun u => u.get (11, l, t) ≤ MAX128) ?_ h
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, MAX128]
  sym_wp

set_option maxHeartbeats 1000000 in
theorem update_limit_max (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (l t : Nat)
    (h : s.get (11, l, t) ≤ MAX128) : (step account_keychain account_keychain.ops[10] args arrs s).get (11, l, t) ≤ MAX128 := by
  refine step_of_wp (Q := fun u => u.get (11, l, t) ≤ MAX128) ?_ h
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, MAX128]
  sym_wp

/-- account_keychain.tl step invariant max_u128_row: a limit row's max that
is a u128 stays one (apply_limit and update_spending_limit require it). -/
theorem max_u128_row : ∀ o ∈ account_keychain.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (l t : Nat),
    s.get (11, l, t) ≤ MAX128 → (step account_keychain o args arrs s).get (11, l, t) ≤ MAX128 := by
  intro o ho args arrs s l t h
  obtain ⟨i, hi, rfl⟩ := List.getElem_of_mem ho
  by_cases h7 : i = 7
  · subst h7; exact apply_limit_max args arrs s l t h
  by_cases h10 : i = 10
  · subst h10; exact update_limit_max args arrs s l t h
  have hf := max_frame i hi h7 h10
  have := anti_step account_keychain _ 11 hf.2 args arrs s l t
  omega

/-- Along every run a limit row's max stays a u128. -/
theorem max_u128_reach {s u : Store} (hr : Reach account_keychain 25 s u) (l t : Nat)
    (h : s.get (11, l, t) ≤ MAX128) : u.get (11, l, t) ≤ MAX128 := by
  refine reach_inv (sp := account_keychain) (ts := 25) (fun w => w.get (11, l, t) ≤ MAX128) ?_ ?_ hr h
  · intro o ho args arrs w hw; exact max_u128_row o ho args arrs w l t hw
  · intro st a b v w hh hw
    have : st ≠ 11 := by obtain ⟨hh, _⟩ := hh; rintro rfl; exact absurd hh (by decide +kernel)
    rw [Store.get_set]; split
    · rename_i he; simp only [Prod.mk.injEq] at he; omega
    · exact hw

end Invariants.Keychain

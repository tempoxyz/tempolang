/-
  nonce.tl, op by op, over the Lean semantics of its ops (Ledger.Specs.nonce,
  the parser bridge's AST of the source whose sha256 is nonce.sha256): what a
  completed increment_nonce and check_and_mark_expiring_nonce do, the keyed
  bounds the linear checker cannot state (nonce_u64), key 0 never moving,
  and the replay revert of a live expiring nonce. Every theorem holds for
  every argument and every state its premises name.

  Cells: nonces[a][k] is (0, a, k), expiring_nonce_seen[h] is (1, h, 0),
  expiring_nonce_ring[i] (2, i, 0), the ring pointer (3, 0, 0),
  block_timestamp (5, 0, 0), pre_t11 (6, 0, 0). Arguments: increment_nonce
  (account, nonce_key) = (args 0, args 1); check_and_mark_expiring_nonce
  (hash, valid_before, idx) = (args 0, args 1, args 2).
-/
import Invariants.Nonce.Sym
import Ledger.Specs.nonce

open Ledger Ledger.Specs Ledger.Sym

namespace Invariants.Nonce

/-- The cells the theorems name are the spec's states of those names. -/
theorem layout : nonce.stateIdx "nonces" = 0 ∧ nonce.stateIdx "expiring_nonce_seen" = 1 ∧
    nonce.stateIdx "expiring_nonce_ring" = 2 ∧ nonce.stateIdx "expiring_nonce_ring_ptr" = 3 ∧
    nonce.stateIdx "block_timestamp" = 5 ∧ nonce.stateIdx "pre_t11" = 6 := by decide +kernel

theorem ops_names : nonce.ops.map (·.name) =
    ["increment_nonce", "check_and_mark_expiring_nonce", "get_nonce"] := by decide +kernel

theorem u128 : nonce.u128 = fun _ => false := u128_false nonce (by decide +kernel)

/-- u64::MAX, the nonce's width. -/
abbrev U64_MAX : Nat := 18446744073709551615

/-- increment_nonce. -/
abbrev incr : Op := nonce.ops[0]
/-- check_and_mark_expiring_nonce. -/
abbrev mark : Op := nonce.ops[1]

/-- A completed increment_nonce had a nonzero key and a nonce below u64::MAX,
and raised that one nonce by exactly one: the state after it is the state
before with nonces[account][nonce_key] + 1, nothing else. -/
theorem incr_ok (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp nonce incr args arrs s).1 = .ok) :
    args 1 ≠ 0 ∧ s.get (0, args 0, args 1) < U64_MAX ∧
      step nonce incr args arrs s = s.set (0, args 0, args 1) (s.get (0, args 0, args 1) + 1) := by
  refine ok_of_wp (Q := fun t => args 1 ≠ 0 ∧ s.get (0, args 0, args 1) < U64_MAX ∧
      t = s.set (0, args 0, args 1) (s.get (0, args 0, args 1) + 1)) ?_ hok
  rw [u128]
  simp only [incr, nonce, List.getElem_cons_zero]
  sym_simp
  and_intros <;> intros <;> first | assumption | rfl

/-- increment_nonce completes exactly when the key is nonzero and the nonce
is below u64::MAX (the spec's completes / reverts clauses). -/
theorem incr_completes (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hk : args 1 ≠ 0) (hn : s.get (0, args 0, args 1) < U64_MAX) :
    (runOp nonce incr args arrs s).1 = .ok := by
  have hw : s.get (0, args 0, args 1) + 1 < W256 := by
    have : U64_MAX < W256 := by decide
    omega
  simp only [runOp]
  rw [u128]
  simp only [incr, nonce, List.getElem_cons_zero, execB, execS, evalCond, Ctx.eval, evalE,
    ok_bind, Cmp.holds, assignStep, AOp.apply, hk, hn, hw, decide_true, decide_false, ↓reduceIte,
    Bool.false_and, Bool.false_eq_true, ne_eq, not_false_eq_true, bind, Except.bind]

/-- Key 0 is the protocol nonce: no op of nonce.tl moves nonces[a][0]. -/
theorem key0_frozen : ∀ o ∈ nonce.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a : Nat),
    (step nonce o args arrs s).get (0, a, 0) = s.get (0, a, 0) := by
  intro o ho args arrs s a
  refine step_of_wp (Q := fun t => t.get (0, a, 0) = s.get (0, a, 0)) ?_ rfl
  rw [u128]
  simp only [nonce] at ho
  ops_cases ho <;> sym_wp

/-- nonce.tl step invariant nonce_u64: a nonce stays a u64. -/
theorem nonce_u64 : ∀ o ∈ nonce.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat),
    s.get (0, a, k) ≤ U64_MAX → (step nonce o args arrs s).get (0, a, k) ≤ U64_MAX := by
  intro o ho args arrs s a k h
  simp only [U64_MAX] at h ⊢
  refine step_of_wp (Q := fun t => t.get (0, a, k) ≤ 18446744073709551615) ?_ h
  rw [u128]
  simp only [nonce] at ho
  ops_cases ho <;> sym_wp

/-- A live expiring nonce (seen[h] past the block timestamp) is untouched by
every op: neither marked again nor evicted. -/
theorem live_untouched : ∀ o ∈ nonce.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (h : Nat),
    s.get (5, 0, 0) < s.get (1, h, 0) → (step nonce o args arrs s).get (1, h, 0) = s.get (1, h, 0) := by
  intro o ho args arrs s h hl
  refine step_of_wp (Q := fun t => t.get (1, h, 0) = s.get (1, h, 0)) ?_ rfl
  rw [u128]
  simp only [nonce] at ho
  ops_cases ho <;> sym_wp

/-- No op of nonce.tl writes the block timestamp or the fork flag (the
host's externs). -/
theorem externs_kept : ∀ o ∈ nonce.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (st a b : Nat),
    5 ≤ st → (step nonce o args arrs s).get (st, a, b) = s.get (st, a, b) := by
  intro o ho args arrs s st a b hst
  refine step_of_wp (Q := fun t => t.get (st, a, b) = s.get (st, a, b)) ?_ rfl
  rw [u128]
  simp only [nonce] at ho
  ops_cases ho <;> sym_wp

/-- Replay: marking a hash that is still live reverts (InvalidExpiringNonceExpiry
or ExpiringNonceReplay), whatever its valid_before and slot, and leaves the
state as it was. -/
theorem mark_live_reverts (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hl : s.get (5, 0, 0) < s.get (1, args 0, 0)) :
    (runOp nonce mark args arrs s).1 ≠ .ok ∧ step nonce mark args arrs s = s := by
  refine stop_of_wp ?_
  rw [u128]
  simp only [mark, nonce, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

/-- An expired valid_before (at or before the block timestamp) never marks. -/
theorem mark_expired_reverts (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (he : args 1 ≤ s.get (5, 0, 0)) :
    (runOp nonce mark args arrs s).1 ≠ .ok ∧ step nonce mark args arrs s = s := by
  refine stop_of_wp ?_
  rw [u128]
  simp only [mark, nonce, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

/-- A completed mark records the hash at valid_before, which was in the
window (now, now + 300] (30 s before T11), the hash was not live before,
and the block timestamp is unchanged. -/
theorem mark_ok (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp nonce mark args arrs s).1 = .ok) :
    (step nonce mark args arrs s).get (1, args 0, 0) = args 1 ∧
      s.get (5, 0, 0) < args 1 ∧ args 1 - s.get (5, 0, 0) ≤ 300 ∧
      (s.get (6, 0, 0) = 1 → args 1 - s.get (5, 0, 0) ≤ 30) ∧
      s.get (1, args 0, 0) ≤ s.get (5, 0, 0) ∧
      (step nonce mark args arrs s).get (5, 0, 0) = s.get (5, 0, 0) := by
  refine ok_of_wp (Q := fun t => t.get (1, args 0, 0) = args 1 ∧
      s.get (5, 0, 0) < args 1 ∧ args 1 - s.get (5, 0, 0) ≤ 300 ∧
      (s.get (6, 0, 0) = 1 → args 1 - s.get (5, 0, 0) ≤ 30) ∧
      s.get (1, args 0, 0) ≤ s.get (5, 0, 0) ∧ t.get (5, 0, 0) = s.get (5, 0, 0)) ?_ hok
  rw [u128]
  simp only [mark, nonce, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

end Invariants.Nonce

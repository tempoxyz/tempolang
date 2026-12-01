/-
  account_keychain.tl: revocation is permanent, a revoked or expired key
  never spends, and a spend stays within its key's limit, over the Lean
  semantics of its ops (Ledger.Specs.account_keychain, the parser bridge's
  AST of the source whose sha256 is account_keychain.sha256). Op by op for
  every argument and every state its premises name, and over whole runs
  (Ledger.Run.Reach: any ops, any arguments, the host writing externs and
  never moving the clock back).

  Cells: key_expiry[a][k] is (6, a, k), key_enforce (7, a, k), key_revoked
  (8, a, k), limit_remaining[l][t] (10, l, t), limit_max (11, l, t),
  limit_period (12, l, t), limit_period_end (13, l, t), transaction_key
  (17, 0, 0), tx_origin (18, 0, 0), block_timestamp (25, 0, 0). A bool cell
  holds 1 for true and 0 for false. Arguments: authorize_key*, revoke_key
  take (sender, key_id, ..) as (args 0, args 1); authorize_transfer takes
  (account, limit_key, token, amount, next_end) as args 0..4,
  authorize_approve (account, limit_key, token, old_approval, new_approval,
  next_end) as args 0..5.
-/
import Invariants.Nonce.Sym
import Invariants.Nonce.Run
import Ledger.Specs.account_keychain

open Ledger Ledger.Specs Ledger.Sym Ledger.Run

namespace Invariants.Keychain

theorem layout : account_keychain.stateIdx "key_expiry" = 6 ∧ account_keychain.stateIdx "key_enforce" = 7 ∧
    account_keychain.stateIdx "key_revoked" = 8 ∧ account_keychain.stateIdx "limit_remaining" = 10 ∧
    account_keychain.stateIdx "limit_max" = 11 ∧ account_keychain.stateIdx "limit_period" = 12 ∧
    account_keychain.stateIdx "limit_period_end" = 13 ∧ account_keychain.stateIdx "transaction_key" = 17 ∧
    account_keychain.stateIdx "tx_origin" = 18 ∧ account_keychain.stateIdx "block_timestamp" = 25 := by
  decide +kernel

theorem ops_names : account_keychain.ops.map (·.name) =
    ["authorize_key", "authorize_key_with_witness", "get_transaction_key", "is_admin_key",
     "is_key_authorization_witness_burned", "set_transaction_key", "set_tx_origin", "apply_limit",
     "burn_key_authorization_witness", "revoke_key", "update_spending_limit", "set_allowed_calls",
     "remove_allowed_calls", "authorize_transfer", "authorize_approve", "refund_spending_limit",
     "get_key", "get_remaining_limit"] := by decide +kernel

theorem u128 : account_keychain.u128 = fun _ => false := u128_false account_keychain (by decide +kernel)

/-- max_u256, the T7 "nothing left this period" sentinel. -/
abbrev MAX : Nat := 115792089237316195423570985008687907853269984665640564039457584007913129639935

/-- authorize_key. -/
abbrev authKey : Op := account_keychain.ops[0]
/-- authorize_key_with_witness. -/
abbrev authKeyW : Op := account_keychain.ops[1]
/-- revoke_key. -/
abbrev revoke : Op := account_keychain.ops[9]
/-- authorize_transfer. -/
abbrev xfer : Op := account_keychain.ops[13]
/-- authorize_approve. -/
abbrev approve : Op := account_keychain.ops[14]

/-- Every op but authorize_key* writes key_revoked only to true; every op
but authorize_key* and revoke_key leaves key_expiry and key_revoked alone. -/
theorem rest_frame : ∀ i (h : i < account_keychain.ops.length), i ≠ 0 → i ≠ 1 →
    okB (onceTest 8 1) account_keychain.ops[i].body = true ∧ okB (onceTest 6 0) account_keychain.ops[i].body = true ∧
    (i ≠ 9 → okB (monoTest 6) account_keychain.ops[i].body = true ∧ okB (antiTest 6) account_keychain.ops[i].body = true ∧
      okB (monoTest 8) account_keychain.ops[i].body = true ∧ okB (antiTest 8) account_keychain.ops[i].body = true) := by
  decide +kernel

/-! ## Revocation is permanent -/

set_option maxHeartbeats 1000000 in
theorem authKey_revoked (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat)
    (h : s.get (8, a, k) = 1) : (step account_keychain authKey args arrs s).get (8, a, k) = 1 := by
  refine step_of_wp (Q := fun t => t.get (8, a, k) = 1) ?_ h
  rw [u128]
  simp only [authKey, account_keychain, List.getElem_cons_zero]
  sym_wp

set_option maxHeartbeats 1000000 in
theorem authKeyW_revoked (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat)
    (h : s.get (8, a, k) = 1) : (step account_keychain authKeyW args arrs s).get (8, a, k) = 1 := by
  refine step_of_wp (Q := fun t => t.get (8, a, k) = 1) ?_ h
  rw [u128]
  simp only [authKeyW, account_keychain, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

/-- account_keychain.tl step invariant revoked_once: a revoked key stays
revoked (authorize_key* refuse a revoked key before writing the flag;
revoke_key sets it; nothing else writes it). -/
theorem revoked_once : ∀ o ∈ account_keychain.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat),
    s.get (8, a, k) = 1 → (step account_keychain o args arrs s).get (8, a, k) = 1 := by
  intro o ho args arrs s a k h
  obtain ⟨i, hi, rfl⟩ := List.getElem_of_mem ho
  by_cases h0 : i = 0
  · subst h0; exact authKey_revoked args arrs s a k h
  by_cases h1 : i = 1
  · subst h1; exact authKeyW_revoked args arrs s a k h
  exact once_step _ _ 8 1 (rest_frame i hi h0 h1).1 args arrs s a k h

set_option maxHeartbeats 1000000 in
theorem authKey_dead (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat)
    (h : s.get (8, a, k) = 1) (he : s.get (6, a, k) = 0) : (step account_keychain authKey args arrs s).get (6, a, k) = 0 := by
  refine step_of_wp (Q := fun t => t.get (6, a, k) = 0) ?_ he
  rw [u128]
  simp only [authKey, account_keychain, List.getElem_cons_zero]
  sym_wp

set_option maxHeartbeats 1000000 in
theorem authKeyW_dead (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat)
    (h : s.get (8, a, k) = 1) (he : s.get (6, a, k) = 0) : (step account_keychain authKeyW args arrs s).get (6, a, k) = 0 := by
  refine step_of_wp (Q := fun t => t.get (6, a, k) = 0) ?_ he
  rw [u128]
  simp only [authKeyW, account_keychain, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

/-- account_keychain.tl step invariant revoked_dead: a revoked key with no
expiry never gets one back (it cannot be re-authorized). -/
theorem revoked_dead : ∀ o ∈ account_keychain.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat),
    s.get (8, a, k) = 1 → s.get (6, a, k) = 0 → (step account_keychain o args arrs s).get (6, a, k) = 0 := by
  intro o ho args arrs s a k h he
  obtain ⟨i, hi, rfl⟩ := List.getElem_of_mem ho
  by_cases h0 : i = 0
  · subst h0; exact authKey_dead args arrs s a k h he
  by_cases h1 : i = 1
  · subst h1; exact authKeyW_dead args arrs s a k h he
  exact once_step _ _ 6 0 (rest_frame i hi h0 h1).2.1 args arrs s a k he

/-! ## A spend needs a live key, within its limit -/

set_option maxHeartbeats 1000000 in
/-- A completed authorize_transfer by an access key of the transaction's
origin had that key unrevoked, authorized (expiry set) and unexpired, and,
when the key enforces limits, spent within them: for a non-periodic row amount <= remaining and the
row goes down by exactly amount; in a current period amount <= remaining,
or remaining is the sentinel and amount is 0; at a rollover amount <= max. -/
theorem xfer_ok (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp account_keychain xfer args arrs s).1 = .ok)
    (hk : s.get (17, 0, 0) ≠ 0) (ho : args 0 = s.get (18, 0, 0)) :
    s.get (8, args 0, s.get (17, 0, 0)) = 0 ∧ s.get (6, args 0, s.get (17, 0, 0)) ≠ 0 ∧
      s.get (25, 0, 0) < s.get (6, args 0, s.get (17, 0, 0)) ∧
      (s.get (7, args 0, s.get (17, 0, 0)) = 1 →
        (s.get (12, args 1, args 2) = 0 → args 3 ≤ s.get (10, args 1, args 2) ∧
          (step account_keychain xfer args arrs s).get (10, args 1, args 2) = s.get (10, args 1, args 2) - args 3) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (25, 0, 0) < s.get (13, args 1, args 2) →
          args 3 ≤ s.get (10, args 1, args 2) ∧ s.get (10, args 1, args 2) ≠ MAX ∨
            s.get (10, args 1, args 2) = MAX ∧ args 3 = 0) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (13, args 1, args 2) ≤ s.get (25, 0, 0) →
          args 3 ≤ s.get (11, args 1, args 2))) := by
  refine ok_of_wp (Q := fun t => s.get (8, args 0, s.get (17, 0, 0)) = 0 ∧ s.get (6, args 0, s.get (17, 0, 0)) ≠ 0 ∧
      s.get (25, 0, 0) < s.get (6, args 0, s.get (17, 0, 0)) ∧
      (s.get (7, args 0, s.get (17, 0, 0)) = 1 →
        (s.get (12, args 1, args 2) = 0 → args 3 ≤ s.get (10, args 1, args 2) ∧
          t.get (10, args 1, args 2) = s.get (10, args 1, args 2) - args 3) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (25, 0, 0) < s.get (13, args 1, args 2) →
          args 3 ≤ s.get (10, args 1, args 2) ∧ s.get (10, args 1, args 2) ≠ MAX ∨
            s.get (10, args 1, args 2) = MAX ∧ args 3 = 0) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (13, args 1, args 2) ≤ s.get (25, 0, 0) →
          args 3 ≤ s.get (11, args 1, args 2)))) ?_ hok
  rw [u128]
  simp only [xfer, account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, MAX]
  sym_wp

set_option maxHeartbeats 1000000 in
/-- A completed authorize_approve that raises an approval (new > old) by an
access key of the transaction's origin had that key unrevoked, authorized
and unexpired, and the increase fits the limit as in xfer_ok. -/
theorem approve_ok (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp account_keychain approve args arrs s).1 = .ok)
    (hk : s.get (17, 0, 0) ≠ 0) (ho : args 0 = s.get (18, 0, 0)) (hi : args 3 < args 4) :
    s.get (8, args 0, s.get (17, 0, 0)) = 0 ∧ s.get (6, args 0, s.get (17, 0, 0)) ≠ 0 ∧
      s.get (25, 0, 0) < s.get (6, args 0, s.get (17, 0, 0)) ∧
      (s.get (7, args 0, s.get (17, 0, 0)) = 1 →
        (s.get (12, args 1, args 2) = 0 → args 4 - args 3 ≤ s.get (10, args 1, args 2) ∧
          (step account_keychain approve args arrs s).get (10, args 1, args 2) =
            s.get (10, args 1, args 2) - (args 4 - args 3)) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (25, 0, 0) < s.get (13, args 1, args 2) →
          args 4 - args 3 ≤ s.get (10, args 1, args 2) ∧ s.get (10, args 1, args 2) ≠ MAX) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (13, args 1, args 2) ≤ s.get (25, 0, 0) →
          args 4 - args 3 ≤ s.get (11, args 1, args 2))) := by
  refine ok_of_wp (Q := fun t => s.get (8, args 0, s.get (17, 0, 0)) = 0 ∧ s.get (6, args 0, s.get (17, 0, 0)) ≠ 0 ∧
      s.get (25, 0, 0) < s.get (6, args 0, s.get (17, 0, 0)) ∧
      (s.get (7, args 0, s.get (17, 0, 0)) = 1 →
        (s.get (12, args 1, args 2) = 0 → args 4 - args 3 ≤ s.get (10, args 1, args 2) ∧
          t.get (10, args 1, args 2) = s.get (10, args 1, args 2) - (args 4 - args 3)) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (25, 0, 0) < s.get (13, args 1, args 2) →
          args 4 - args 3 ≤ s.get (10, args 1, args 2) ∧ s.get (10, args 1, args 2) ≠ MAX) ∧
        (s.get (12, args 1, args 2) ≠ 0 → s.get (13, args 1, args 2) ≤ s.get (25, 0, 0) →
          args 4 - args 3 ≤ s.get (11, args 1, args 2)))) ?_ hok
  rw [u128]
  simp only [approve, account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, MAX]
  sym_wp

/-- A spend by the transaction's origin under a revoked key reverts. -/
theorem xfer_revoked_reverts (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hk : s.get (17, 0, 0) ≠ 0) (ho : args 0 = s.get (18, 0, 0)) (hr : s.get (8, args 0, s.get (17, 0, 0)) = 1) :
    (runOp account_keychain xfer args arrs s).1 ≠ .ok := fun hok => by
  have := (xfer_ok args arrs s hok hk ho).1; omega

/-- A spend by the transaction's origin under a key at or past its expiry
reverts. -/
theorem xfer_expired_reverts (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hk : s.get (17, 0, 0) ≠ 0) (ho : args 0 = s.get (18, 0, 0))
    (he : s.get (6, args 0, s.get (17, 0, 0)) ≤ s.get (25, 0, 0)) :
    (runOp account_keychain xfer args arrs s).1 ≠ .ok := fun hok => by
  have := (xfer_ok args arrs s hok hk ho).2.2.1; omega

theorem approve_revoked_reverts (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hk : s.get (17, 0, 0) ≠ 0) (ho : args 0 = s.get (18, 0, 0)) (hi : args 3 < args 4)
    (hr : s.get (8, args 0, s.get (17, 0, 0)) = 1) :
    (runOp account_keychain approve args arrs s).1 ≠ .ok := fun hok => by
  have := (approve_ok args arrs s hok hk ho hi).1; omega

theorem approve_expired_reverts (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hk : s.get (17, 0, 0) ≠ 0) (ho : args 0 = s.get (18, 0, 0)) (hi : args 3 < args 4)
    (he : s.get (6, args 0, s.get (17, 0, 0)) ≤ s.get (25, 0, 0)) :
    (runOp account_keychain approve args arrs s).1 ≠ .ok := fun hok => by
  have := (approve_ok args arrs s hok hk ho hi).2.2.1; omega

/-! ## Over whole runs -/

/-- The host writes only externs: never key_expiry (6) or key_revoked (8). -/
theorem host_cells {st a b v : Nat} {s : Store} (h : HostOk account_keychain 25 st a b v s) :
    st ≠ 6 ∧ st ≠ 8 := by
  obtain ⟨h, _⟩ := h
  constructor <;> rintro rfl <;> exact absurd h (by decide +kernel)

theorem host_keeps {st a b v : Nat} {s : Store} (h : HostOk account_keychain 25 st a b v s) (a' k : Nat) :
    (s.set (st, a, b) v).get (6, a', k) = s.get (6, a', k) ∧ (s.set (st, a, b) v).get (8, a', k) = s.get (8, a', k) := by
  have := host_cells h
  constructor <;> rw [Store.get_set] <;> split <;> (try rfl) <;>
    (rename_i he; simp only [Prod.mk.injEq] at he; omega)

/-- Along every run a revoked key stays revoked. -/
theorem revoked_reach {s t : Store} (hr : Reach account_keychain 25 s t) (a k : Nat) (h : s.get (8, a, k) = 1) :
    t.get (8, a, k) = 1 := by
  refine reach_inv (sp := account_keychain) (ts := 25) (fun u => u.get (8, a, k) = 1) ?_ ?_ hr h
  · intro o ho args arrs u hu; exact revoked_once o ho args arrs u a k hu
  · intro st a' b' v u hh hu; rw [(host_keeps hh a k).2]; exact hu

set_option maxHeartbeats 1000000 in
/-- A completed revoke_key marks the key revoked. -/
theorem revoke_ok (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp account_keychain revoke args arrs s).1 = .ok) :
    (step account_keychain revoke args arrs s).get (8, args 0, args 1) = 1 := by
  refine ok_of_wp (Q := fun t => t.get (8, args 0, args 1) = 1) ?_ hok
  rw [u128]
  simp only [revoke, account_keychain, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

/-- Permanent revocation: once revoke_key of (a, k) completes, in every
later state of every run a spend by a (the transaction's origin) under
access key k reverts: authorize_transfer, and authorize_approve raising an
approval. -/
theorem revoke_permanent (args : Nat → Nat) (arrs : Nat → List Nat) (s t : Store)
    (hok : (runOp account_keychain revoke args arrs s).1 = .ok)
    (hr : Reach account_keychain 25 (step account_keychain revoke args arrs s) t)
    (args' : Nat → Nat) (arrs' : Nat → List Nat) (hk : t.get (17, 0, 0) = args 1) (hk0 : args 1 ≠ 0)
    (ha : args' 0 = args 0) (ho : args' 0 = t.get (18, 0, 0)) :
    (runOp account_keychain xfer args' arrs' t).1 ≠ .ok ∧
      (args' 3 < args' 4 → (runOp account_keychain approve args' arrs' t).1 ≠ .ok) := by
  have hrv := revoked_reach hr (args 0) (args 1) (revoke_ok args arrs s hok)
  have h1 : t.get (8, args' 0, t.get (17, 0, 0)) = 1 := by rw [ha, hk]; exact hrv
  exact ⟨xfer_revoked_reverts args' arrs' t (by omega) ho h1,
    fun hi => approve_revoked_reverts args' arrs' t (by omega) ho hi h1⟩

set_option maxHeartbeats 1000000 in
theorem authKey_expiry (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat)
    (he : s.get (6, a, k) ≠ 0) : (step account_keychain authKey args arrs s).get (6, a, k) = s.get (6, a, k) := by
  refine step_of_wp (Q := fun t => t.get (6, a, k) = s.get (6, a, k)) ?_ rfl
  rw [u128]
  simp only [authKey, account_keychain, List.getElem_cons_zero]
  sym_wp

set_option maxHeartbeats 1000000 in
theorem authKeyW_expiry (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat)
    (he : s.get (6, a, k) ≠ 0) : (step account_keychain authKeyW args arrs s).get (6, a, k) = s.get (6, a, k) := by
  refine step_of_wp (Q := fun t => t.get (6, a, k) = s.get (6, a, k)) ?_ rfl
  rw [u128]
  simp only [authKeyW, account_keychain, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

set_option maxHeartbeats 1000000 in
theorem revoke_fate (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a k : Nat) :
    (step account_keychain revoke args arrs s).get (6, a, k) = s.get (6, a, k) ∨
      (step account_keychain revoke args arrs s).get (8, a, k) = 1 := by
  refine step_of_wp (Q := fun t => t.get (6, a, k) = s.get (6, a, k) ∨ t.get (8, a, k) = 1) ?_ (Or.inl rfl)
  rw [u128]
  simp only [revoke, account_keychain, List.getElem_cons_zero, List.getElem_cons_succ]
  sym_wp

/-- What every run keeps about a key authorized with expiry e: its expiry
is still e, or it is revoked. No op re-authorizes a key with an expiry or
extends one. -/
def Fate (a k e : Nat) (u : Store) : Prop := u.get (6, a, k) = e ∨ u.get (8, a, k) = 1

theorem fate_step (a k e : Nat) (he : e ≠ 0) : ∀ o ∈ account_keychain.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
    Fate a k e s → Fate a k e (step account_keychain o args arrs s) := by
  intro o ho args arrs s hf
  rcases hf with hf | hf
  · obtain ⟨i, hi, rfl⟩ := List.getElem_of_mem ho
    by_cases h0 : i = 0
    · subst h0; left; rw [authKey_expiry args arrs s a k (by omega)]; exact hf
    by_cases h1 : i = 1
    · subst h1; left; rw [authKeyW_expiry args arrs s a k (by omega)]; exact hf
    by_cases h9 : i = 9
    · subst h9
      rcases revoke_fate args arrs s a k with h | h
      · left; rw [h]; exact hf
      · right; exact h
    have hr := ((rest_frame i hi h0 h1).2.2 h9)
    left
    have := mono_step account_keychain _ 6 hr.1 args arrs s a k
    have := anti_step account_keychain _ 6 hr.2.1 args arrs s a k
    omega
  · right; exact revoked_once o ho args arrs s a k hf

theorem fate_reach {s t : Store} (hr : Reach account_keychain 25 s t) (a k e : Nat) (he : e ≠ 0)
    (hs : Fate a k e s) : Fate a k e t := by
  refine reach_inv (sp := account_keychain) (ts := 25) (Fate a k e) (fate_step a k e he) ?_ hr hs
  intro st a' b' v u hh hu
  unfold Fate at hu ⊢
  rw [(host_keeps hh a k).1, (host_keeps hh a k).2]; exact hu

/-- An expired key never spends: from a state where key k of account a has
expiry e, in every later state of every run whose clock has reached e, a
spend by a (the transaction's origin) under k reverts. -/
theorem expired_never_spends {s t : Store} (hr : Reach account_keychain 25 s t) (a k : Nat)
    (he0 : s.get (6, a, k) ≠ 0) (hclock : s.get (6, a, k) ≤ t.get (25, 0, 0))
    (args' : Nat → Nat) (arrs' : Nat → List Nat) (hk : t.get (17, 0, 0) = k) (hk0 : k ≠ 0)
    (ha : args' 0 = a) (ho : args' 0 = t.get (18, 0, 0)) :
    (runOp account_keychain xfer args' arrs' t).1 ≠ .ok ∧
      (args' 3 < args' 4 → (runOp account_keychain approve args' arrs' t).1 ≠ .ok) := by
  rcases fate_reach hr a k _ he0 (Or.inl rfl) with hf | hf
  · have h1 : t.get (6, args' 0, t.get (17, 0, 0)) ≤ t.get (25, 0, 0) := by rw [ha, hk, hf]; exact hclock
    exact ⟨xfer_expired_reverts args' arrs' t (by omega) ho h1,
      fun hi => approve_expired_reverts args' arrs' t (by omega) ho hi h1⟩
  · have h1 : t.get (8, args' 0, t.get (17, 0, 0)) = 1 := by rw [ha, hk]; exact hf
    exact ⟨xfer_revoked_reverts args' arrs' t (by omega) ho h1,
      fun hi => approve_revoked_reverts args' arrs' t (by omega) ho hi h1⟩

end Invariants.Keychain


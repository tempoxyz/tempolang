/-
  account_keychain.tl: TEMPO-ACCOUNT-GRANT-AUTHORITY's ledger part. The
  guard admin_caller (tx_origin == sender unless pre_t2, before
  key_sig_type, key_expiry, key_revoked, key_admin, witnesses, is_scoped,
  scope_target) as a theorem over the Lean semantics, with the T14 rule of
  ensure_admin_caller that the guard does not state: a grant signed by an
  access key (transaction_key != 0) completes only from T6, and from T14
  only when that key is the caller's own unretired root, never an admin key.
  Per op (a grant op that completes started where its caller passed
  ensure_admin_caller), per step (a grant cell that changes changed in such
  an op, at the caller's own row for the cells keyed by account), and over
  whole runs (Ledger.Run.Reach: the host writes only externs).

  Cells: key_sig_type (5, a, k), key_expiry (6, a, k), key_enforce (7, a, k),
  key_revoked (8, a, k), key_admin (9, a, k), is_scoped (14, l, 0),
  scope_target (15, l, t), witnesses (16, a, w), transaction_key (17, 0, 0),
  tx_origin (18, 0, 0), retired_root (21, a, 0), pre_t2 (28, 0, 0), pre_t6
  (30, 0, 0), pre_t14 (32, 0, 0); a bool cell holds 1 for true. The grant
  ops (authorize_key, authorize_key_with_witness,
  burn_key_authorization_witness, revoke_key, update_spending_limit,
  set_allowed_calls, remove_allowed_calls: ops 0, 1, 8, 9, 10, 11, 12) take
  the caller as args 0. is_scoped and scope_target are keyed by the limit
  key, a witness the spec does not tie to the caller.
-/
import Invariants.Keychain.Revoke
import Ledger.Contract
import Invariants.Controls

open Ledger Ledger.Specs Ledger.Sym Ledger.Run

namespace Invariants.Keychain

theorem grant_layout : account_keychain.stateIdx "key_sig_type" = 5 ∧ account_keychain.stateIdx "key_admin" = 9 ∧
    account_keychain.stateIdx "is_scoped" = 14 ∧ account_keychain.stateIdx "scope_target" = 15 ∧
    account_keychain.stateIdx "witnesses" = 16 ∧ account_keychain.stateIdx "retired_root" = 21 ∧
    account_keychain.stateIdx "pre_t2" = 28 ∧ account_keychain.stateIdx "pre_t6" = 30 ∧
    account_keychain.stateIdx "pre_t14" = 32 := by
  decide +kernel

/-- The states guard admin_caller names. -/
abbrev grantSt : List Nat := [5, 6, 8, 9, 14, 15, 16]

/-- What ensure_admin_caller requires of the state an op by caller sender
starts in: the caller is the transaction's origin (from T2), and an access
key signs only from T6 on, and from T14 only as the caller's own unretired
root key. -/
def AdminCaller (s : Store) (sender : Nat) : Prop :=
  (s.get (28, 0, 0) = 1 ∨ (s.get (18, 0, 0) ≠ 0 ∧ s.get (18, 0, 0) = sender)) ∧
  (s.get (17, 0, 0) ≠ 0 → s.get (30, 0, 0) = 0 ∧
    (s.get (32, 0, 0) ≠ 1 → s.get (17, 0, 0) = sender ∧ s.get (21, sender, 0) ≠ 1))

theorem step_of_stop {sp : Spec} {o : Op} {args : Nat → Nat} {arrs : Nat → List Nat} {s : Store}
    (h : (runOp sp o args arrs s).1 ≠ .ok) : step sp o args arrs s = s := by
  unfold step runOp at *
  split
  · rename_i c hc; simp [hc] at h
  · rfl

/-- A grant op that completes started where its caller passed ensure_admin_caller. -/
def GrantOk (i : Nat) : Prop := ∀ (h : i < account_keychain.ops.length) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
  (runOp account_keychain account_keychain.ops[i] args arrs s).1 = .ok → AdminCaller s (args 0)

set_option maxHeartbeats 4000000 in
/-- authorize_key. -/
theorem grant_ok_0 : GrantOk 0 := by
  intro h args arrs s hok
  refine ok_of_wp (Q := fun _ => AdminCaller s (args 0)) ?_ hok
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, AdminCaller]
  sym_wp

set_option maxHeartbeats 4000000 in
/-- authorize_key_with_witness. -/
theorem grant_ok_1 : GrantOk 1 := by
  intro h args arrs s hok
  refine ok_of_wp (Q := fun _ => AdminCaller s (args 0)) ?_ hok
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, AdminCaller]
  sym_wp

set_option maxHeartbeats 4000000 in
/-- burn_key_authorization_witness. -/
theorem grant_ok_8 : GrantOk 8 := by
  intro h args arrs s hok
  refine ok_of_wp (Q := fun _ => AdminCaller s (args 0)) ?_ hok
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, AdminCaller]
  sym_wp

set_option maxHeartbeats 4000000 in
/-- revoke_key. -/
theorem grant_ok_9 : GrantOk 9 := by
  intro h args arrs s hok
  refine ok_of_wp (Q := fun _ => AdminCaller s (args 0)) ?_ hok
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, AdminCaller]
  sym_wp

set_option maxHeartbeats 4000000 in
/-- update_spending_limit. -/
theorem grant_ok_10 : GrantOk 10 := by
  intro h args arrs s hok
  refine ok_of_wp (Q := fun _ => AdminCaller s (args 0)) ?_ hok
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, AdminCaller]
  sym_wp

set_option maxHeartbeats 4000000 in
/-- set_allowed_calls. -/
theorem grant_ok_11 : GrantOk 11 := by
  intro h args arrs s hok
  refine ok_of_wp (Q := fun _ => AdminCaller s (args 0)) ?_ hok
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, AdminCaller]
  sym_wp

set_option maxHeartbeats 4000000 in
/-- remove_allowed_calls. -/
theorem grant_ok_12 : GrantOk 12 := by
  intro h args arrs s hok
  refine ok_of_wp (Q := fun _ => AdminCaller s (args 0)) ?_ hok
  rw [u128]
  simp only [account_keychain, List.getElem_cons_zero, List.getElem_cons_succ, AdminCaller]
  sym_wp

/-- The other ops write none of the guard's states. -/
theorem grant_rest : ∀ i (h : i < account_keychain.ops.length), i ∉ [0, 1, 8, 9, 10, 11, 12] →
    okB (frameTest ((List.range 33).filter (· ∉ grantSt))) account_keychain.ops[i].body = true := by
  decide +kernel

/-- Every op writes key_sig_type, key_expiry, key_enforce, key_revoked,
key_admin and witnesses only at key 0 = args 0, and no loop rebinds it. -/
theorem grant_keyed : ∀ i (h : i < account_keychain.ops.length), ∀ st ∈ [5, 6, 7, 8, 9, 16],
    kfB st 0 account_keychain.ops[i].body = true := by
  decide +kernel

/-- TEMPO-ACCOUNT-GRANT-AUTHORITY, per op: whenever an op of the keychain
changes a cell of a state the guard names, the op is a grant op, its caller
(args 0) passed ensure_admin_caller in the state before it, and a cell keyed
by account is the caller's own. -/
theorem grant_authority : ∀ i (h : i < account_keychain.ops.length) (args : Nat → Nat) (arrs : Nat → List Nat)
    (s : Store) (st a b : Nat), st ∈ grantSt →
    (step account_keychain account_keychain.ops[i] args arrs s).get (st, a, b) ≠ s.get (st, a, b) →
      i ∈ [0, 1, 8, 9, 10, 11, 12] ∧ AdminCaller s (args 0) ∧ (st ≠ 14 → st ≠ 15 → a = args 0) := by
  intro i h args arrs s st a b hst hne
  have hgi : i ∈ [0, 1, 8, 9, 10, 11, 12] := by
    refine Classical.byContradiction fun hn => ?_
    exact hne (frame_step account_keychain _ _ (grant_rest i h hn) args arrs s st a b
      (by simp only [List.mem_filter, List.mem_range, decide_eq_true_eq, not_and, Decidable.not_not]; intro _; exact hst))
  have hok : (runOp account_keychain account_keychain.ops[i] args arrs s).1 = .ok := by
    refine Classical.byContradiction fun hs => ?_; exact hne (by rw [step_of_stop hs])
  refine ⟨hgi, ?_, ?_⟩
  · simp only [List.mem_cons, List.not_mem_nil, or_false] at hgi
    rcases hgi with rfl | rfl | rfl | rfl | rfl | rfl | rfl
    · exact grant_ok_0 h args arrs s hok
    · exact grant_ok_1 h args arrs s hok
    · exact grant_ok_8 h args arrs s hok
    · exact grant_ok_9 h args arrs s hok
    · exact grant_ok_10 h args arrs s hok
    · exact grant_ok_11 h args arrs s hok
    · exact grant_ok_12 h args arrs s hok
  · intro h14 h15
    refine Classical.byContradiction fun ha => ?_
    have hk : st ∈ [5, 6, 7, 8, 9, 16] := by
      simp only [List.mem_cons, List.not_mem_nil, or_false] at hst ⊢; omega
    exact hne (kframe_step account_keychain _ st 0 (grant_keyed i h st hk) args arrs s a b ha)

/-- The host writes only externs, none of the guard's states. -/
theorem grant_host {st a b v : Nat} {s : Store} (h : HostOk account_keychain 25 st a b v s) :
    st ∉ grantSt := by
  obtain ⟨h, _⟩ := h
  intro hm
  simp only [List.mem_cons, List.not_mem_nil, or_false] at hm
  rcases hm with rfl | rfl | rfl | rfl | rfl | rfl | rfl <;> exact absurd h (by decide +kernel)

/-- TEMPO-ACCOUNT-GRANT-AUTHORITY over whole runs: along any run of the
keychain (any ops, any arguments, the host writing externs), a cell of a
state the guard names that differs at the end was changed by a grant op,
in a state of that run where its caller passed ensure_admin_caller, at the
caller's own row for the cells keyed by account. -/
theorem grant_reach {s t : Store} (hr : Reach account_keychain 25 s t) (st a b : Nat) (hst : st ∈ grantSt)
    (hne : t.get (st, a, b) ≠ s.get (st, a, b)) :
    ∃ (u : Store) (i : Nat) (h : i < account_keychain.ops.length) (args : Nat → Nat) (arrs : Nat → List Nat),
      Reach account_keychain 25 s u ∧ i ∈ [0, 1, 8, 9, 10, 11, 12] ∧
      (step account_keychain account_keychain.ops[i] args arrs u).get (st, a, b) ≠ u.get (st, a, b) ∧
      AdminCaller u (args 0) ∧ (st ≠ 14 → st ≠ 15 → a = args 0) := by
  induction hr with
  | refl => exact absurd rfl hne
  | @op s t o ho args arrs _ ih =>
    obtain ⟨i, h, rfl⟩ := List.getElem_of_mem ho
    by_cases hc : (step account_keychain account_keychain.ops[i] args arrs s).get (st, a, b) = s.get (st, a, b)
    · obtain ⟨u, j, hj, args', arrs', hu, rest⟩ := ih (by rw [hc] at *; exact hne)
      exact ⟨u, j, hj, args', arrs', .op _ ho args arrs hu, rest⟩
    · obtain ⟨hg, hadm, hkey⟩ := grant_authority i h args arrs s st a b hst hc
      exact ⟨s, i, h, args, arrs, .refl s, hg, hc, hadm, hkey⟩
  | @host s t st' a' b' v hh _ ih =>
    have hc : (s.set (st', a', b') v).get (st, a, b) = s.get (st, a, b) := by
      rw [Store.get_set]; split
      · rename_i he; simp only [Prod.mk.injEq] at he; exact absurd (he.1 ▸ hst) (grant_host hh)
      · rfl
    obtain ⟨u, j, hj, args', arrs', hu, rest⟩ := ih (by rw [hc] at *; exact hne)
    exact ⟨u, j, hj, args', arrs', .host st' a' b' v hh hu, rest⟩

/-! ## Control: the premises hold in runs that complete -/

/-- authorize_key of key 7 for account 5 (expiry 10, no limits), with
tx_origin 5 and no access key, completes and sets the expiry; with tx_origin
6 it reverts; signed by 5's admin access key 9 it reverts from T14 and
completes before T14 (pre_t14), where the admin key may still sign. -/
theorem grant_runs :
    let s := Controls.upds Store.empty [((18, 0, 0), 5)]
    let ar : Nat → Nat := fun i => [5, 7, 0, 10, 0].getD i 0
    let adm := Controls.upds s [((17, 0, 0), 9), ((6, 5, 9), 100), ((9, 5, 9), 1)]
    (runOp account_keychain authKey ar (fun _ => []) s).1 = .ok ∧
      (step account_keychain authKey ar (fun _ => []) s).get (6, 5, 7) = 10 ∧
    (runOp account_keychain authKey ar (fun _ => []) (s.set (18, 0, 0) 6)).1 = .stop (.revert "UnauthorizedCaller") ∧
    (runOp account_keychain authKey ar (fun _ => []) adm).1 = .stop (.revert "UnauthorizedCaller") ∧
    (runOp account_keychain authKey ar (fun _ => []) (adm.set (32, 0, 0) 1)).1 = .ok := by
  decide +kernel

end Invariants.Keychain

/-
  TIP-20 authorization, proved for every op of examples/tip20.tl (the
  parser bridge's AST Ledger.Specs.tip20, bound to the source by its
  sha256; scripts/ledger-axioms.sh checks the binding), on every argument
  and from every state. An op that reverts or faults leaves the state as it
  was, so "changes a cell" implies "completed".

  - TEMPO-TIP20-ROLE-AUTHZ, per op: mint, mint_with_memo, burn,
    burn_with_memo (ISSUER_ROLE), pause (PAUSE_ROLE), unpause
    (UNPAUSE_ROLE), burn_blocked (BURN_BLOCKED_ROLE), burn_at (BURN_AT_ROLE)
    and the admin's configuration ops (DEFAULT_ADMIN_ROLE) complete only
    when their caller (argument 0, the parameter named sender) held the
    role in the state the op started from (tip20_role_authz).
  - Op-agnostic forms: whatever op raises total_supply had a caller with
    ISSUER_ROLE; whatever op lowers it had ISSUER_ROLE, BURN_BLOCKED_ROLE or
    BURN_AT_ROLE; paused changes only under PAUSE_ROLE or UNPAUSE_ROLE; the
    supply cap, the policy id, the logo and the quote tokens change only
    under DEFAULT_ADMIN_ROLE; a role cell changes only under the role's
    admin role or by its holder renouncing it; a role's admin role changes
    only under its current admin role; a permit nonce moves only under a
    valid permit signature.
  - Pause: while paused, no op changes any balance or the total supply.
  - Allowances: only transfer_from, transfer_from_with_memo, approve and
    permit write an allowance cell.
  The role ids are the spec's constants (keccak256 of the role names).
-/
import Invariants.Tip20.Guard
import Ledger.Specs.tip20

open Ledger Ledger.Specs

namespace Invariants.Tip20

def DEFAULT_ADMIN_ROLE : Nat := 0
def PAUSE_ROLE : Nat := 0x139c2898040ef16910dc9f44dc697df79363da767d8bc92f2e310312b816e46d
def UNPAUSE_ROLE : Nat := 0x265b220c5a8891efdd9e1b1b7fa72f257bd5169f8d87e319cf3dad6ff52b94ae
def ISSUER_ROLE : Nat := 0x114e74f6ea3bd819998f78687bfcb11b140da08e9b7d222fa9c1f1ba1f2aa122
def BURN_BLOCKED_ROLE : Nat := 0x7408fdc0d31c7bcb349eab611f5d1168acd4303574993f8cdc98b1cd18c41cae
def BURN_AT_ROLE : Nat := 0x39f6ee57cf2acaf8eab1056c2dcc3068f1f3d6a61e4777cf2bfdad7b1df90a27

/-- require roles[sender][r] (roles is state 6). -/
def roleAtom (r : Nat) : Atom := { op := .eq, l := .cell 6 (.arg 0) (.lit r), r := .lit 1 }
/-- require !paused (state 4). -/
def unpausedAtom : Atom := { op := .eq, l := .cell 4 (.lit 0) (.lit 0), r := .lit 0 }
/-- require roles[sender][role_admins[role]] (role is argument 1). -/
def roleAdminAtom : Atom := { op := .eq, l := .cell 6 (.arg 0) (.cell 7 (.arg 1) (.lit 0)), r := .lit 1 }
/-- require roles[sender][role] (renounce_role). -/
def ownRoleAtom : Atom := { op := .eq, l := .cell 6 (.arg 0) (.arg 1), r := .lit 1 }
/-- require permit_signature_ok (state 21). -/
def signedAtom : Atom := { op := .eq, l := .cell 21 (.lit 0) (.lit 0), r := .lit 1 }

@[simp] theorem atomAt_role (s : Store) (args : Nat → Nat) (r : Nat) :
    AtomAt s args (roleAtom r) ↔ s.get (6, args 0, r) = 1 := by
  simp [AtomAt, roleAtom, evalE, Cmp.holds, bind, Except.bind]
@[simp] theorem atomAt_unpaused (s : Store) (args : Nat → Nat) :
    AtomAt s args unpausedAtom ↔ s.get (4, 0, 0) = 0 := by
  simp [AtomAt, unpausedAtom, evalE, Cmp.holds, bind, Except.bind]
@[simp] theorem atomAt_roleAdmin (s : Store) (args : Nat → Nat) :
    AtomAt s args roleAdminAtom ↔ s.get (6, args 0, s.get (7, args 1, 0)) = 1 := by
  simp [AtomAt, roleAdminAtom, evalE, Cmp.holds, bind, Except.bind]
@[simp] theorem atomAt_ownRole (s : Store) (args : Nat → Nat) :
    AtomAt s args ownRoleAtom ↔ s.get (6, args 0, args 1) = 1 := by
  simp [AtomAt, ownRoleAtom, evalE, Cmp.holds, bind, Except.bind]
@[simp] theorem atomAt_signed (s : Store) (args : Nat → Nat) :
    AtomAt s args signedAtom ↔ s.get (21, 0, 0) = 1 := by
  simp [AtomAt, signedAtom, evalE, Cmp.holds, bind, Except.bind]

/-- The state layout the theorems name cells by. -/
theorem tip20_layout :
    tip20.stateIdx "balance" = 0 ∧ tip20.stateIdx "allowance" = 1 ∧ tip20.stateIdx "total_supply" = 2 ∧
    tip20.stateIdx "supply_cap" = 3 ∧ tip20.stateIdx "paused" = 4 ∧ tip20.stateIdx "transfer_policy_id" = 5 ∧
    tip20.stateIdx "roles" = 6 ∧ tip20.stateIdx "role_admins" = 7 ∧ tip20.stateIdx "permit_nonces" = 8 ∧
    tip20.stateIdx "logo_uri" = 9 ∧ tip20.stateIdx "next_quote_token" = 10 ∧ tip20.stateIdx "quote_token" = 11 ∧
    tip20.stateIdx "reward_balance" = 12 ∧ tip20.stateIdx "may_send" = 13 ∧ tip20.stateIdx "may_receive" = 14 ∧
    tip20.stateIdx "may_mint_to" = 15 ∧ tip20.stateIdx "invalid_recipient" = 16 ∧
    tip20.stateIdx "reserved_recipient" = 17 ∧ tip20.stateIdx "protected" = 18 ∧
    tip20.stateIdx "permit_signature_ok" = 21 := by
  decide +kernel

/-- Every op but permit (whose first parameter is owner, the signer) takes
its caller as its first parameter, sender. -/
theorem tip20_callers : ∀ o ∈ tip20.ops, o.name ≠ "permit" → o.params.head?.map (·.name) = some "sender" := by
  have h : tip20.ops.all (fun o => o.name == "permit" || firstParam o "sender") = true := by decide +kernel
  intro o ho hn
  have := List.all_eq_true.mp h o ho
  simp only [Bool.or_eq_true, beq_iff_eq, hn, false_or, firstParam] at this
  simpa using this

/-- The role each role-gated op requires of its caller. -/
def tip20Role : String → Option Nat
  | "mint" | "mint_with_memo" | "burn" | "burn_with_memo" => some ISSUER_ROLE
  | "pause" => some PAUSE_ROLE
  | "unpause" => some UNPAUSE_ROLE
  | "burn_blocked" => some BURN_BLOCKED_ROLE
  | "burn_at" => some BURN_AT_ROLE
  | "set_supply_cap" | "change_transfer_policy_id" | "set_logo_uri" | "set_next_quote_token"
  | "complete_quote_token_update" => some DEFAULT_ADMIN_ROLE
  | _ => none

/-- TEMPO-TIP20-ROLE-AUTHZ: every role-gated op of tip20.tl exists, and
completes only when its caller held the op's role in the state it started
from. -/
theorem tip20_role_authz :
    (∀ n ∈ ["mint", "mint_with_memo", "burn", "burn_with_memo", "pause", "unpause", "burn_blocked", "burn_at",
        "set_supply_cap", "change_transfer_policy_id", "set_logo_uri", "set_next_quote_token",
        "complete_quote_token_update"], ∃ o ∈ tip20.ops, o.name = n) ∧
    ∀ o ∈ tip20.ops, ∀ r, tip20Role o.name = some r →
      o.params.head?.map (·.name) = some "sender" ∧
      ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
        (runOp tip20 o args arrs s).1 = .ok → s.get (6, args 0, r) = 1 := by
  refine ⟨ops_exist tip20 _ (by decide +kernel), fun o ho r hr => ?_⟩
  have h := gate_sound tip20 (fun n => (tip20Role n).map roleAtom) (by decide +kernel) o ho (roleAtom r)
    (by simp [hr])
  exact ⟨h.1, fun args arrs s hok => (atomAt_role s args r).mp (h.2 args arrs s hok)⟩

/-- Whatever op raises the total supply was called by a holder of ISSUER_ROLE. -/
theorem tip20_supply_up_issuer : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
    s.get (2, 0, 0) < (step tip20 o args arrs s).get (2, 0, 0) → s.get (6, args 0, ISSUER_ROLE) = 1 := by
  intro o ho args arrs s h
  obtain ⟨x, hx, hat⟩ := guarded_raise tip20 2 [roleAtom ISSUER_ROLE] (by decide +kernel) o ho args arrs s 0 0 h
  simp only [List.mem_singleton] at hx; subst hx; simpa using hat

/-- Whatever op lowers the total supply was called by a holder of
ISSUER_ROLE (burn), BURN_BLOCKED_ROLE or BURN_AT_ROLE. -/
theorem tip20_supply_down_burner : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
    (step tip20 o args arrs s).get (2, 0, 0) < s.get (2, 0, 0) →
      s.get (6, args 0, ISSUER_ROLE) = 1 ∨ s.get (6, args 0, BURN_BLOCKED_ROLE) = 1 ∨
        s.get (6, args 0, BURN_AT_ROLE) = 1 := by
  intro o ho args arrs s h
  obtain ⟨x, hx, hat⟩ := guarded_lower tip20 2 [roleAtom ISSUER_ROLE, roleAtom BURN_BLOCKED_ROLE,
    roleAtom BURN_AT_ROLE] (by decide +kernel) o ho args arrs s 0 0 h
  simp only [List.mem_cons, List.not_mem_nil, or_false] at hx
  rcases hx with rfl | rfl | rfl <;> simp_all

/-- While paused, no op changes any balance or the total supply. -/
theorem tip20_paused_frozen : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
    s.get (4, 0, 0) ≠ 0 → ∀ a b, (step tip20 o args arrs s).get (0, a, b) = s.get (0, a, b) ∧
      (step tip20 o args arrs s).get (2, a, b) = s.get (2, a, b) := by
  intro o ho args arrs s hp a b
  refine ⟨Classical.byContradiction fun hne => ?_, Classical.byContradiction fun hne => ?_⟩
  · obtain ⟨x, hx, hat⟩ := guarded_change tip20 0 [unpausedAtom] (by decide +kernel) o ho args arrs s a b hne
    simp only [List.mem_singleton] at hx; subst hx; exact hp (by simpa using hat)
  · obtain ⟨x, hx, hat⟩ := guarded_change tip20 2 [unpausedAtom] (by decide +kernel) o ho args arrs s a b hne
    simp only [List.mem_singleton] at hx; subst hx; exact hp (by simpa using hat)

/-- paused changes only under PAUSE_ROLE or UNPAUSE_ROLE. -/
theorem tip20_paused_by_roles : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
    (step tip20 o args arrs s).get (4, 0, 0) ≠ s.get (4, 0, 0) →
      s.get (6, args 0, PAUSE_ROLE) = 1 ∨ s.get (6, args 0, UNPAUSE_ROLE) = 1 := by
  intro o ho args arrs s h
  obtain ⟨x, hx, hat⟩ := guarded_change tip20 4 [roleAtom PAUSE_ROLE, roleAtom UNPAUSE_ROLE]
    (by decide +kernel) o ho args arrs s 0 0 h
  simp only [List.mem_cons, List.not_mem_nil, or_false] at hx
  rcases hx with rfl | rfl <;> simp_all

/-- The admin's configuration (supply_cap, transfer_policy_id, logo_uri,
next_quote_token, quote_token: states 3, 5, 9, 10, 11) changes only under
DEFAULT_ADMIN_ROLE. -/
theorem tip20_config_by_admin : ∀ v ∈ [3, 5, 9, 10, 11], ∀ o ∈ tip20.ops,
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20 o args arrs s).get (v, a, b) ≠ s.get (v, a, b) → s.get (6, args 0, DEFAULT_ADMIN_ROLE) = 1 := by
  intro v hv o ho args arrs s a b h
  have key : guardedAnyTest tip20 v [roleAtom DEFAULT_ADMIN_ROLE] = true := by
    simp only [List.mem_cons, List.not_mem_nil, or_false] at hv
    rcases hv with rfl | rfl | rfl | rfl | rfl <;> decide +kernel
  obtain ⟨x, hx, hat⟩ := guarded_change tip20 v _ key o ho args arrs s a b h
  simp only [List.mem_singleton] at hx; subst hx; simpa using hat

/-- A role cell roles[a][r] changes only when the caller holds the admin
role of the op's role argument, or renounces a role it holds. -/
theorem tip20_roles_by_admin : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
    (step tip20 o args arrs s).get (6, a, b) ≠ s.get (6, a, b) →
      s.get (6, args 0, s.get (7, args 1, 0)) = 1 ∨ s.get (6, args 0, args 1) = 1 := by
  intro o ho args arrs s a b h
  obtain ⟨x, hx, hat⟩ := guarded_change tip20 6 [roleAdminAtom, ownRoleAtom] (by decide +kernel) o ho args arrs s a b h
  simp only [List.mem_cons, List.not_mem_nil, or_false] at hx
  rcases hx with rfl | rfl <;> simp_all

/-- A role's admin role changes only under the role's current admin role. -/
theorem tip20_role_admins_by_admin : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
    (step tip20 o args arrs s).get (7, a, b) ≠ s.get (7, a, b) → s.get (6, args 0, s.get (7, args 1, 0)) = 1 := by
  intro o ho args arrs s a b h
  obtain ⟨x, hx, hat⟩ := guarded_change tip20 7 [roleAdminAtom] (by decide +kernel) o ho args arrs s a b h
  simp only [List.mem_singleton] at hx; subst hx; simpa using hat

/-- A permit nonce moves only under a valid permit signature. -/
theorem tip20_nonce_signed : ∀ o ∈ tip20.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
    (step tip20 o args arrs s).get (8, a, b) ≠ s.get (8, a, b) → s.get (21, 0, 0) = 1 := by
  intro o ho args arrs s a b h
  obtain ⟨x, hx, hat⟩ := guarded_change tip20 8 [signedAtom] (by decide +kernel) o ho args arrs s a b h
  simp only [List.mem_singleton] at hx; subst hx; simpa using hat

/-- Only transfer_from, transfer_from_with_memo, approve and permit write
an allowance. -/
theorem tip20_allowance_writers : ∀ o ∈ tip20.ops,
    o.name ∉ ["transfer_from", "transfer_from_with_memo", "approve", "permit"] →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step tip20 o args arrs s).get (1, a, b) = s.get (1, a, b) :=
  writers_sound tip20 1 _ (by decide +kernel)

end Invariants.Tip20

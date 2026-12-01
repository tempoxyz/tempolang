/-
  Per-op contracts of configurable_account.tl (examples/precompiles/), proved
  over the Lean semantics of its ops (Ledger.Specs.configurable_account, the
  parser bridge's AST of the source at Ledger.Specs.configurable_account.sha256).
  These are tempo's account step checks at level (a), the ledger part of
  each (CATALOGUE.md): what an op that completes says about the state before
  it (its authorization requires, Ledger/Contract.lean's leadReq_pre) and the
  exact state after it (the only cells it changes and their new values).
  The transient words tx_origin, directly_authorized_account and
  upgrade_eligibility are ledger state here; that the handler seeds them from
  the transaction (its sender, its outer quorum, its authorization list) is
  node behaviour (level c).

  States: configurable 0, config_version 1, tx_origin 2,
  directly_authorized_account 3, upgrade_eligibility 4, invalid_code 14.
  Constants: U64_MAX = 2^64 - 1, HAS_AUTHORIZATION_LIST = 0, PRIMITIVE_ROOT = 2.
-/
import Ledger.Contract
import Ledger.Specs.configurable_account
import Invariants.Controls

open Ledger Ledger.Specs

namespace Invariants

/-- The state indices these theorems use, as the spec declares them. -/
theorem configurable_account_states :
    configurable_account.stateIdx "configurable" = 0 ∧ configurable_account.stateIdx "config_version" = 1 ∧
    configurable_account.stateIdx "tx_origin" = 2 ∧
    configurable_account.stateIdx "directly_authorized_account" = 3 ∧
    configurable_account.stateIdx "upgrade_eligibility" = 4 ∧
    configurable_account.stateIdx "invalid_code" = 14 := by decide +kernel

/-- TEMPO-ACCOUNT-UPDATE-QUORUM (ledger part): an owner update that completes
was called by its own account, which the transaction directly authorized
(directly_authorized_account == sender), on an account with a commitment,
at the version it names. -/
theorem configurable_account_update_config_auth (o : Op)
    (ho : configurable_account.op? "update_config" = some o)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : (runOp configurable_account o args arrs s).1 = .ok) :
    args 0 ≠ 0 ∧ s.get (3, 0, 0) = args 0 ∧ s.get (0, args 0, 0) = 1 ∧
      args 1 = s.get (1, args 0, 0) ∧ args 1 < 2 ^ 64 - 1 := by
  simp only [configurable_account, Spec.op?, List.find?] at ho
  simp at ho
  subst ho
  have hp := leadReq_pre _ _ args arrs s h
  simp [leadReq, AtomPre, evalE, Cmp.holds, bind, Except.bind] at hp
  omega

/-- TEMPO-ACCOUNT-UPDATE-VERSION (the version) and update_config's modifies
clause: an owner update that completes bumps config_version[sender] by 1 and
changes no other cell. -/
theorem configurable_account_update_config_post (o : Op)
    (ho : configurable_account.op? "update_config" = some o)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : (runOp configurable_account o args arrs s).1 = .ok) :
    step configurable_account o args arrs s = s.set (1, args 0, 0) (s.get (1, args 0, 0) + 1) := by
  simp only [configurable_account, Spec.op?, List.find?] at ho
  simp at ho
  subst ho
  unfold step runOp at *
  split at h
  · rename_i c hc
    simp only [execB_require, execB_assign, bind_ok, execB_nil] at hc
    obtain ⟨-, -, -, -, -, -, -, -, -, -, c1, ha, rfl⟩ := hc
    obtain ⟨v, a, b, nv, hv, hka, hkb, hnv, -, rfl⟩ := assignStep_ok ha
    simp only [Ctx.eval, evalE, Except.ok.injEq] at hv hka hkb
    subst hv hka hkb
    simp only [AOp.apply] at hnv
    split at hnv
    · simp only [Except.ok.injEq] at hnv; subst hnv; rfl
    · cases hnv
  · cases h

/-- TEMPO-ACCOUNT-UPGRADE-ROOT and TEMPO-ACCOUNT-UPGRADE-FRESH (ledger part):
a migration that completes was a direct call by the account itself
(tx_origin == sender), signed by its primitive root key without an
authorization list (upgrade_eligibility == PRIMITIVE_ROOT, which is not
HAS_AUTHORIZATION_LIST), of an account with no code and no commitment. -/
theorem configurable_account_upgrade_account_auth (o : Op)
    (ho : configurable_account.op? "upgrade_account" = some o)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : (runOp configurable_account o args arrs s).1 = .ok) :
    s.get (2, 0, 0) = args 0 ∧ s.get (4, 0, 0) = 2 ∧ s.get (4, 0, 0) ≠ 0 ∧
      s.get (14, args 0, 0) = 0 ∧ s.get (0, args 0, 0) = 0 := by
  simp only [configurable_account, Spec.op?, List.find?] at ho
  simp at ho
  subst ho
  have hp := leadReq_pre _ _ args arrs s h
  simp [leadReq, AtomPre, evalE, Cmp.holds, bind, Except.bind] at hp
  omega

/-- TEMPO-ACCOUNT-UPGRADE-CONFIG (version 1) and upgrade_account's modifies
clause: a migration that completes sets configurable[sender] and
config_version[sender] = 1 and changes no other cell. -/
theorem configurable_account_upgrade_account_post (o : Op)
    (ho : configurable_account.op? "upgrade_account" = some o)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : (runOp configurable_account o args arrs s).1 = .ok) :
    step configurable_account o args arrs s = (s.set (0, args 0, 0) 1).set (1, args 0, 0) 1 := by
  simp only [configurable_account, Spec.op?, List.find?] at ho
  simp at ho
  subst ho
  unfold step runOp at *
  split at h
  · rename_i c hc
    simp only [execB_require, execB_assign, bind_ok, execB_nil] at hc
    obtain ⟨-, -, -, -, -, -, -, c1, ha1, c2, ha2, rfl⟩ := hc
    obtain ⟨v, a, b, nv, hv, hka, hkb, hnv, -, rfl⟩ := assignStep_ok ha1
    simp only [Ctx.eval, evalE, Except.ok.injEq] at hv hka hkb
    subst hv hka hkb
    simp only [AOp.apply, Except.ok.injEq] at hnv
    subst hnv
    obtain ⟨v, a, b, nv, hv, hka, hkb, hnv, -, rfl⟩ := assignStep_ok ha2
    simp only [Ctx.eval, evalE, Except.ok.injEq] at hv hka hkb
    subst hv hka hkb
    simp only [AOp.apply, Except.ok.injEq] at hnv
    subst hnv
    rfl
  · cases h

/-- register's contract: it always completes, and for an account without a
commitment sets configurable[account] and config_version[account] = version;
for one with a commitment it changes nothing. -/
theorem configurable_account_register_post (o : Op)
    (ho : configurable_account.op? "register" = some o)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    (runOp configurable_account o args arrs s).1 = .ok ∧
    step configurable_account o args arrs s =
      if s.get (0, args 0, 0) = 0 then (s.set (0, args 0, 0) 1).set (1, args 0, 0) (args 1) else s := by
  simp only [configurable_account, Spec.op?, List.find?] at ho
  simp at ho
  subst ho
  unfold step runOp
  by_cases h0 : s.get (0, args 0, 0) = 0
  · simp [execB, execS, evalCond, Ctx.eval, evalE, Cmp.holds, h0, assignStep, AOp.apply, Spec.u128,
      bind, Except.bind, configurable_account]
  · simp [execB, execS, evalCond, Ctx.eval, evalE, Cmp.holds, h0, bind, Except.bind]

/-- set_authority writes only the transient words (tx_origin,
directly_authorized_account, upgrade_eligibility). -/
theorem configurable_account_set_authority_frame (o : Op)
    (ho : configurable_account.op? "set_authority" = some o)
    (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (st a b : Nat) (hst : st ∉ [2, 3, 4]) :
    (step configurable_account o args arrs s).get (st, a, b) = s.get (st, a, b) := by
  simp only [configurable_account, Spec.op?, List.find?] at ho
  simp at ho
  subst ho
  exact frame_step _ _ [2, 3, 4] (by decide +kernel) args arrs s st a b hst

/-- TEMPO-ACCOUNT-COMMITMENT-BY-SELF (ledger frame): an op changes an
account's commitment (configurable[a] or config_version[a]) only as
register of an account without one, or as that account's own owner update
or migration (a == sender), whose authorization
configurable_account_update_config_auth and
configurable_account_upgrade_account_auth state. -/
theorem configurable_account_commitment_by_self :
    ∀ o ∈ configurable_account.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (st a b : Nat),
      st ≤ 1 → (step configurable_account o args arrs s).get (st, a, b) ≠ s.get (st, a, b) →
      a = args 0 ∧ b = 0 ∧ (o.name = "update_config" ∨ o.name = "upgrade_account" ∨
        (o.name = "register" ∧ s.get (0, a, 0) = 0)) := by
  intro o ho args arrs s st a b hst hne
  have hops := ho
  simp only [configurable_account, List.mem_cons, List.not_mem_nil, or_false] at hops
  have key : ∀ (s' : Store), s' = s ∨ (∃ v w, s' = (s.set (0, args 0, 0) v).set (1, args 0, 0) w) ∨
      (∃ v, s' = s.set (1, args 0, 0) v) →
      s'.get (st, a, b) ≠ s.get (st, a, b) → a = args 0 ∧ b = 0 := by
    intro s' hs' hn
    rcases hs' with rfl | ⟨v, w, rfl⟩ | ⟨v, rfl⟩
    · exact absurd rfl hn
    · simp only [Store.get_set] at hn
      by_cases h1 : (st, a, b) = (1, args 0, 0)
      · cases h1; exact ⟨rfl, rfl⟩
      · by_cases h2 : (st, a, b) = (0, args 0, 0)
        · cases h2; exact ⟨rfl, rfl⟩
        · simp [h1, h2] at hn
    · simp only [Store.get_set] at hn
      by_cases h1 : (st, a, b) = (1, args 0, 0)
      · cases h1; exact ⟨rfl, rfl⟩
      · simp [h1] at hn
  have hop : ∀ n, o.name = n → o ∈ configurable_account.ops → configurable_account.op? n = some o := by
    intro n hn hm
    rcases hops with rfl | rfl | rfl | rfl <;> subst hn <;> rfl
  have hcase : ∀ (P : Store → Prop), (∀ s', P s' → s'.get (st, a, b) ≠ s.get (st, a, b) → a = args 0 ∧ b = 0) →
      ((runOp configurable_account o args arrs s).1 = .ok → P (step configurable_account o args arrs s)) →
      (∀ s', s' = s → P s') → a = args 0 ∧ b = 0 := by
    intro P hP hok hrefl
    by_cases hc : (runOp configurable_account o args arrs s).1 = .ok
    · exact hP _ (hok hc) hne
    · apply hP _ (hrefl _ ?_) hne
      unfold step; unfold runOp at hc ⊢; split <;> simp_all
  rcases hops with h | h | h | h
  · -- update_config
    have hn : o.name = "update_config" := by rw [h]
    have hk := hcase (fun s' => s' = s ∨ (∃ v w, s' = (s.set (0, args 0, 0) v).set (1, args 0, 0) w) ∨
        (∃ v, s' = s.set (1, args 0, 0) v)) key
      (fun hc => .inr (.inr ⟨_, configurable_account_update_config_post o (hop _ hn ho) args arrs s hc⟩))
      (fun _ h => .inl h)
    exact ⟨hk.1, hk.2, .inl hn⟩
  · -- set_authority
    have hn : o.name = "set_authority" := by rw [h]
    exact absurd (configurable_account_set_authority_frame o (hop _ hn ho) args arrs s st a b
      (by simp; omega)) hne
  · -- upgrade_account
    have hn : o.name = "upgrade_account" := by rw [h]
    have hk := hcase (fun s' => s' = s ∨ (∃ v w, s' = (s.set (0, args 0, 0) v).set (1, args 0, 0) w) ∨
        (∃ v, s' = s.set (1, args 0, 0) v)) key
      (fun hc => .inr (.inl ⟨_, _, configurable_account_upgrade_account_post o (hop _ hn ho) args arrs s hc⟩))
      (fun _ h => .inl h)
    exact ⟨hk.1, hk.2, .inr (.inl hn)⟩
  · -- register
    have hn : o.name = "register" := by rw [h]
    have hr := (configurable_account_register_post o (hop _ hn ho) args arrs s).2
    by_cases h0 : s.get (0, args 0, 0) = 0
    · simp only [h0, ↓reduceIte] at hr
      have hk := key _ (.inr (.inl ⟨_, _, hr⟩)) hne
      refine ⟨hk.1, hk.2, .inr (.inr ⟨hn, ?_⟩)⟩
      rw [hk.1]; exact h0
    · simp only [h0, ↓reduceIte] at hr
      exact absurd (by rw [hr]) hne

end Invariants


namespace Invariants.Controls

/-- update_config without its caller check: the authorization atom
(directly_authorized_account == sender) is no longer among its leading
requires, so configurable_account_update_config_auth's proof does not go
through for the mutant. -/
theorem refuse_update_without_caller_check :
    ({ op := .eq, l := .cell 3 (.lit 0) (.lit 0), r := .arg 0 } : Atom) ∈
      leadReq ((configurable_account.op? "update_config").get!.body) ∧
    ({ op := .eq, l := .cell 3 (.lit 0) (.lit 0), r := .arg 0 } : Atom) ∉
      leadReq (((mutate configurable_account "update_config"
        (dropRequire "UnauthorizedConfigurableAccountCaller")).op? "update_config").get!.body) := by
  decide +kernel

/-- An owner update of account 5 at version 3, directly authorized by 5,
completes and moves the version to 4; the same call authorized for 6 reverts. -/
theorem update_config_runs :
    let s := upds Store.empty [((0, 5, 0), 1), ((1, 5, 0), 3), ((3, 0, 0), 5), ((5, 5, 0), 1)]
    let o := (configurable_account.op? "update_config").get!
    (runOp configurable_account o (args3 5 3 0) (fun _ => []) s).1 = .ok ∧
      (step configurable_account o (args3 5 3 0) (fun _ => []) s).get (1, 5, 0) = 4 ∧
    (runOp configurable_account o (args3 5 3 0) (fun _ => []) (s.set (3, 0, 0) 6)).1 =
      .stop (.revert "UnauthorizedConfigurableAccountCaller") := by
  decide +kernel

/-- A migration of a fresh account 5 by itself with a primitive root
completes (configurable, version 1); of an account with a commitment it
reverts. -/
theorem upgrade_account_runs :
    let s := upds Store.empty [((2, 0, 0), 5), ((4, 0, 0), 2)]
    let o := (configurable_account.op? "upgrade_account").get!
    (runOp configurable_account o (args3 5 0 0) (fun _ => []) s).1 = .ok ∧
      (step configurable_account o (args3 5 0 0) (fun _ => []) s).get (0, 5, 0) = 1 ∧
    (runOp configurable_account o (args3 5 0 0) (fun _ => []) (s.set (0, 5, 0) 1)).1 =
      .stop (.revert "AccountAlreadyConfigurable") := by
  decide +kernel

end Invariants.Controls


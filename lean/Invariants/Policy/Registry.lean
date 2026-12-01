/-
  TIP-403 policy registry (examples/precompiles/tip403_registry.tl):
  policy ids only grow, stay u64, and a created policy's type and compound
  sub-policies are written once. Proved over the Lean semantics of the
  spec's ops (Ledger.Specs.tip403_registry, bound to the source by sha256)
  with Invariants.Chk's checker, which steps over the ops' loops
  (create_policy_with_accounts, migrate_transfer_policy_ids): chk refuses
  every op with a loop that writes nothing it tracks.
-/
import Invariants.Policy.Chk
import Ledger.Specs.tip403_registry

open Ledger Ledger.Specs Invariants.Chk

namespace Invariants.Policy

/-- The registry's states the theorems name, by index. -/
theorem tip403_registry_states :
    tip403_registry.stateIdx "policy_id_counter" = 0 ∧ tip403_registry.stateIdx "policy_type" = 1 ∧
    tip403_registry.stateIdx "compound_sender" = 4 ∧ tip403_registry.stateIdx "compound_recipient" = 5 ∧
    tip403_registry.stateIdx "compound_mint_recipient" = 6 := by decide +kernel

/-- tip403_registry.tl invariant counter_bound, as tlc run checks it: the policy id counter fits u64. -/
theorem tip403_registry_counter_bound :
    Kept tip403_registry (fun s => (tip403_registry.inv "counter_bound").holds s = true) :=
  kept_invX tip403_registry "counter_bound" false (by decide +kernel)

/-- tip403_registry.tl invariant created_fit, as tlc run checks it: the id a create op returns fits u64. -/
theorem tip403_registry_created_fit :
    Kept tip403_registry (fun s => (tip403_registry.inv "created_fit").holds s = true) :=
  kept_invX tip403_registry "created_fit" false (by decide +kernel)

/-- The checks behind the two theorems below, decided once: no op lowers the
counter, and every write of a policy's type or compound sub-policies is at
an id at or past both the counter and 2 (the first id a create hands out). -/
theorem tip403_registry_records_chk :
    tip403_registry.ops.all (opX [(1, .scalar 0)] 0 false true false
      [(1, .fresh), (4, .fresh), (5, .fresh), (6, .fresh)] [.sym 0, .lit 2]) = true := by decide +kernel

/-- tip403_registry.tl step invariant counter_mono (old(policy_id_counter) <= policy_id_counter):
no op lowers the policy id counter. -/
theorem tip403_registry_counter_mono :
    ∀ o ∈ tip403_registry.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (0, 0, 0) ≤ (step tip403_registry o args arrs s).get (0, 0, 0) := by
  intro o ho args arrs s
  have := kept_upX tip403_registry [(1, .scalar 0)] false _ _ rfl tip403_registry_records_chk o ho args arrs s
  simp only [linVal, LItem.val] at this; omega

/-- Policy records are written once: every op keeps the type (policy_type) and
the compound sub-policies (compound_sender, compound_recipient,
compound_mint_recipient) of every id below the effective counter
max(policy_id_counter, 2), that is of every existing policy and of the two
built-in ids, which have no record. -/
theorem tip403_registry_records_once :
    ∀ o ∈ tip403_registry.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (id b : Nat),
      (id < s.get (0, 0, 0) ∨ id < 2) → ∀ st ∈ [1, 4, 5, 6],
        (step tip403_registry o args arrs s).get (st, id, b) = s.get (st, id, b) := by
  intro o ho args arrs s id b hid st hst
  have fr := kept_frozen tip403_registry _ _ _ _ _ _ _ rfl tip403_registry_records_chk o ho args arrs s
  have hb : Below [(1, .scalar 0)] [.sym 0, .lit 2] s id := by
    rcases hid with h | h
    · exact ⟨.sym 0, by simp, by simpa [thrVal, rho0, LItem.nval] using h⟩
    · exact ⟨.lit 2, by simp, by simpa [thrVal] using h⟩
  have hm : (st, Mode.fresh) ∈ [(1, Mode.fresh), (4, .fresh), (5, .fresh), (6, .fresh)] := by
    simp only [List.mem_cons, List.not_mem_nil, or_false] at hst ⊢
    rcases hst with rfl | rfl | rfl | rfl <;> simp
  exact (fr st .fresh id b hm).1 rfl hb

/-- Over any sequence of the registry's ops: a policy that exists (its id is
below the counter) keeps its type and compound sub-policies for good. The
counter never falls (counter_mono), so the id stays below it. -/
theorem tip403_registry_type_forever (id b : Nat) (st : Nat) (hst : st ∈ [1, 4, 5, 6]) (v : Nat) :
    ∀ (xs : List (Op × (Nat → Nat) × (Nat → List Nat))) (s : Store), (∀ x ∈ xs, x.1 ∈ tip403_registry.ops) →
      id < s.get (0, 0, 0) → s.get (st, id, b) = v →
      id < (run tip403_registry xs s).get (0, 0, 0) ∧ (run tip403_registry xs s).get (st, id, b) = v := by
  intro xs s hx h1 h2
  exact kept_run tip403_registry (fun s => id < s.get (0, 0, 0) ∧ s.get (st, id, b) = v)
    (fun o ho args arrs s ⟨ha, hb⟩ =>
      ⟨Nat.lt_of_lt_of_le ha (tip403_registry_counter_mono o ho args arrs s),
       by rw [tip403_registry_records_once o ho args arrs s id b (.inl ha) st hst]; exact hb⟩)
    xs s hx ⟨h1, h2⟩

end Invariants.Policy

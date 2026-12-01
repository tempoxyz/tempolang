/-
  Every ensures and modifies clause of TIP-20's value-moving ops, for every
  argument and every state: transfer, transfer_with_memo, transfer_from,
  transfer_from_with_memo and approve of examples/tip20.tl
  (Ledger.Specs.tip20, Ledger.Clauses.tip20) and transfer, transfer_from
  and approve of examples/tip20_core.tl (Ledger.Specs.tip20_core,
  Ledger.Clauses.tip20_core), and approve of tip20_node.

  The generated files (Invariants/Clauses/*) prove the clauses sym_wp
  closes; the balance clauses time out there and are proved here by hand
  from the exact step theorems (Invariants/Tip20/Ops.lean for tip20.tl, and
  core_transfer / core_transfer_from below for tip20_core.tl), stated in
  exactly the generated form. Clause arithmetic is over the naturals
  (truncating -): the step theorems' premises (amount <= balance, the
  credit fits u256) make the clause exact.

  AllHold bundles an op's whole clause set (every ensures clause and the
  modifies clause); the *_all theorems prove it for each op, so the set of
  clauses each op meets is complete, generated and hand proofs together.
-/
import Invariants.Tip20.Ops
import Invariants.Clauses.tip20.transfer
import Invariants.Clauses.tip20.transfer_with_memo
import Invariants.Clauses.tip20.transfer_from
import Invariants.Clauses.tip20.transfer_from_with_memo
import Invariants.Clauses.tip20.approve
import Invariants.Clauses.tip20_core.transfer
import Invariants.Clauses.tip20_core.transfer_from
import Invariants.Clauses.tip20_core.approve
import Invariants.Clauses.tip20_node.approve

open Ledger

namespace Invariants.Tip20.Clauses
open Invariants.Tip20

/-- Every ensures clause and the modifies clause of an op hold between pre and post. -/
def AllHold (c : OpClauses) (pre post : Store) (args : Nat → Nat) : Prop :=
  (∀ e ∈ c.ens, e.Holds pre post args) ∧ ModOk (c.mods.getD []) pre post args

theorem all_ens_of_getD {l : List Ens} {P : Ens → Prop} (h : ∀ i, i < l.length → P (l.getD i default)) :
    ∀ e ∈ l, P e := by
  intro e he
  obtain ⟨i, hi, rfl⟩ := List.getElem_of_mem he
  have := h i hi
  simpa [List.getD, List.getElem?_eq_getElem hi] using this

/-- Close a clause goal once the step is rewritten: unfold the clause, read the cells. -/
macro "clause_close" : tactic => `(tactic| (simp only [Ledger.Clauses.tip20, Ledger.Clauses.tip20_core, List.getD_cons_zero,
    List.getD_cons_succ, Ens.Holds, CAtom, cev, cread, OLD, List.forall_mem_cons, List.forall_mem_nil,
    List.not_mem_nil, Cmp.holds, implies_true, and_true, true_implies, Store.get_set, decide_eq_true_eq,
    Nat.reduceLeDiff, Nat.not_le, Prod.mk.injEq, true_and, and_true] <;> simp +contextual [Store.get_set, decide_eq_true_eq]))

/-! examples/tip20.tl -/

theorem tip20_transfer_ens_0 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 0 default).ens.getD 0 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := tip20_transfer Ledger.Specs.tip20.ops[0] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, -, h6, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have hne := of_decide_eq_true hp
  exact ⟨fun e => absurd e hne, fun e => absurd e.symm hne⟩

theorem tip20_transfer_ens_1 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 0 default).ens.getD 1 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := tip20_transfer Ledger.Specs.tip20.ops[0] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, -, h6, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have he := of_decide_eq_true hp
  rw [he] at h6 ⊢
  simp only [↓reduceIte]
  omega

theorem tip20_transfer_from_ens_2 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 2 default).ens.getD 2 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := tip20_transfer_from Ledger.Specs.tip20.ops[2] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, h5, -, h7, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have hne := of_decide_eq_true hp
  refine ⟨fun e => absurd e hne, ?_⟩
  simp only [show ¬ args 2 = args 1 from fun e => hne e.symm, ↓reduceIte]
  split <;> simp [Store.get_set]

theorem tip20_transfer_from_ens_3 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 2 default).ens.getD 3 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := tip20_transfer_from Ledger.Specs.tip20.ops[2] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, h5, -, h7, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have he := of_decide_eq_true hp
  rw [he] at h7 ⊢
  simp only [↓reduceIte]
  omega

/-! The memo forms run as their plain ops (tip20_transfer_with_memo, tip20_transfer_from_with_memo). -/

theorem tip20_transfer_with_memo_ens_0 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 1 default).ens.getD 0 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s) args := by
  have hm := tip20_transfer_with_memo Ledger.Specs.tip20.ops[1] (List.getElem_mem _) rfl
    Ledger.Specs.tip20.ops[0] (List.getElem_mem _) rfl args arrs s
  have hs : step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s =
      step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s := by unfold step; rw [hm]
  rw [hm] at hok
  rw [hs]
  obtain ⟨hiff, hst⟩ := tip20_transfer Ledger.Specs.tip20.ops[0] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, -, h6, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have hne := of_decide_eq_true hp
  exact ⟨fun e => absurd e hne, fun e => absurd e.symm hne⟩

theorem tip20_transfer_with_memo_ens_1 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 1 default).ens.getD 1 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s) args := by
  have hm := tip20_transfer_with_memo Ledger.Specs.tip20.ops[1] (List.getElem_mem _) rfl
    Ledger.Specs.tip20.ops[0] (List.getElem_mem _) rfl args arrs s
  have hs : step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s =
      step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s := by unfold step; rw [hm]
  rw [hm] at hok
  rw [hs]
  obtain ⟨hiff, hst⟩ := tip20_transfer Ledger.Specs.tip20.ops[0] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, -, h6, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have he := of_decide_eq_true hp
  rw [he] at h6 ⊢
  simp only [↓reduceIte]
  omega

theorem tip20_transfer_from_with_memo_ens_2 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 3 default).ens.getD 2 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s) args := by
  have hm := tip20_transfer_from_with_memo Ledger.Specs.tip20.ops[3] (List.getElem_mem _) rfl
    Ledger.Specs.tip20.ops[2] (List.getElem_mem _) rfl args arrs s
  have hs : step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s =
      step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s := by unfold step; rw [hm]
  rw [hm] at hok
  rw [hs]
  obtain ⟨hiff, hst⟩ := tip20_transfer_from Ledger.Specs.tip20.ops[2] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, h5, -, h7, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have hne := of_decide_eq_true hp
  refine ⟨fun e => absurd e hne, ?_⟩
  simp only [show ¬ args 2 = args 1 from fun e => hne e.symm, ↓reduceIte]
  split <;> simp [Store.get_set]

theorem tip20_transfer_from_with_memo_ens_3 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20.getD 3 default).ens.getD 3 default).Holds s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s) args := by
  have hm := tip20_transfer_from_with_memo Ledger.Specs.tip20.ops[3] (List.getElem_mem _) rfl
    Ledger.Specs.tip20.ops[2] (List.getElem_mem _) rfl args arrs s
  have hs : step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s =
      step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s := by unfold step; rw [hm]
  rw [hm] at hok
  rw [hs]
  obtain ⟨hiff, hst⟩ := tip20_transfer_from Ledger.Specs.tip20.ops[2] (List.getElem_mem _) rfl args arrs s
  obtain ⟨-, -, -, -, h5, -, h7, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have he := of_decide_eq_true hp
  rw [he] at h7 ⊢
  simp only [↓reduceIte]
  omega


/-! examples/tip20_core.tl: its exact step theorems -/

theorem tip20_core_names_nodup : (Ledger.Specs.tip20_core.ops.map (·.name)).Nodup := by decide +kernel

/-- tip20_core's transfer(from, to, amount): completes exactly when to is
not an invalid recipient, amount <= balance[from] and the credit fits u256;
then amount moves from balance[from] to balance[to] and nothing else changes. -/
theorem core_transfer (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    ((runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s).1 = .ok ↔
      s.get (4, args 1, 0) = 0 ∧ args 2 ≤ s.get (0, args 0, 0) ∧
      (s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2 < W256) ∧
    ((runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s).1 = .ok →
      step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s =
        (s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).set (0, args 1, 0)
          ((s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2)) := by
  simp only [Ledger.Specs.tip20_core, List.getElem_cons_zero]
  tip20_run
  by_cases h1 : s.get (4, args 1, 0) = 0 <;> simp [h1]
  by_cases h2 : args 2 ≤ s.get (0, args 0, 0) <;> simp [h2]
  by_cases h3 : (s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2 < W256 <;> simp [h3]

/-- tip20_core's transfer_from(spender, from, to, amount): completes exactly
when to is not an invalid recipient, amount <= allowance[from][spender],
amount <= balance[from] and the credit fits u256. Then the allowance falls
by amount unless it is u256::MAX, amount moves from balance[from] to
balance[to], and nothing else changes. -/
theorem core_transfer_from (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) :
    let A := if s.get (1, args 1, args 0) = MAX_U256 then s
      else s.set (1, args 1, args 0) (s.get (1, args 1, args 0) - args 3)
    let B := A.set (0, args 1, 0) (s.get (0, args 1, 0) - args 3)
    ((runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s).1 = .ok ↔
      s.get (4, args 2, 0) = 0 ∧ args 3 ≤ s.get (1, args 1, args 0) ∧ args 3 ≤ s.get (0, args 1, 0) ∧
      B.get (0, args 2, 0) + args 3 < W256) ∧
    ((runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s).1 = .ok →
      step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s = B.set (0, args 2, 0) (B.get (0, args 2, 0) + args 3)) := by
  delta MAX_U256
  simp only [Ledger.Specs.tip20_core, List.getElem_cons_zero, List.getElem_cons_succ]
  tip20_run
  by_cases h1 : s.get (4, args 2, 0) = 0 <;> simp [h1]
  by_cases h5 : args 3 ≤ s.get (1, args 1, args 0) <;> simp [h5]
  by_cases h7 : args 3 ≤ s.get (0, args 1, 0) <;> simp [h7]
  by_cases h8 : s.get (1, args 1, args 0) = 115792089237316195423570985008687907853269984665640564039457584007913129639935 <;>
    simp [h5, h7, h8, Store.get_set] <;>
    by_cases h9 : (if args 2 = args 1 then s.get (0, args 1, 0) - args 3 else s.get (0, args 2, 0)) + args 3 < W256 <;>
    simp [h9]

theorem core_transfer_ens_0 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20_core.getD 0 default).ens.getD 0 default).Holds s (step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := core_transfer args arrs s
  obtain ⟨-, h2, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have hne := of_decide_eq_true hp
  exact ⟨fun e => absurd e hne, fun e => absurd e.symm hne⟩

theorem core_transfer_ens_1 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20_core.getD 0 default).ens.getD 1 default).Holds s (step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := core_transfer args arrs s
  obtain ⟨-, h2, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have he := of_decide_eq_true hp
  rw [he] at h2 ⊢
  simp only [↓reduceIte]
  omega

theorem core_transfer_from_ens_0 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20_core.getD 4 default).ens.getD 0 default).Holds s (step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := core_transfer_from args arrs s
  obtain ⟨-, h2, h3, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have hne := of_decide_eq_true hp
  refine ⟨fun e => absurd e hne, ?_⟩
  simp only [show ¬ args 2 = args 1 from fun e => hne e.symm, ↓reduceIte]
  split <;> simp [Store.get_set]

theorem core_transfer_from_ens_1 (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s).1 = .ok) :
    ((Ledger.Clauses.tip20_core.getD 4 default).ens.getD 1 default).Holds s (step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s) args := by
  obtain ⟨hiff, hst⟩ := core_transfer_from args arrs s
  obtain ⟨-, h2, h3, -⟩ := hiff.1 hok
  rw [hst hok]
  clear hiff hst hok
  clause_close
  intro hp
  have he := of_decide_eq_true hp
  rw [he] at h3 ⊢
  simp only [↓reduceIte]
  omega


/-! Each op's whole clause set (every ensures clause, the modifies clause). -/

/-- tip20.tl transfer: all 3 ensures clauses and modifies. -/
theorem tip20_transfer_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20.getD 0 default) s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[0] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20.transfer_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20.getD 0 default).ens.length = 3 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact tip20_transfer_ens_0 args arrs s hok
  | 1, _ => exact tip20_transfer_ens_1 args arrs s hok
  | 2, _ => exact Invariants.Clauses.tip20.transfer_ens_2 args arrs s hok
  | _ + 3, h => exact absurd h (by omega)

/-- tip20.tl transfer_with_memo: all 3 ensures clauses and modifies. -/
theorem tip20_transfer_with_memo_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20.getD 1 default) s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[1] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20.transfer_with_memo_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20.getD 1 default).ens.length = 3 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact tip20_transfer_with_memo_ens_0 args arrs s hok
  | 1, _ => exact tip20_transfer_with_memo_ens_1 args arrs s hok
  | 2, _ => exact Invariants.Clauses.tip20.transfer_with_memo_ens_2 args arrs s hok
  | _ + 3, h => exact absurd h (by omega)

/-- tip20.tl transfer_from: all 5 ensures clauses and modifies. -/
theorem tip20_transfer_from_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20.getD 2 default) s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[2] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20.transfer_from_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20.getD 2 default).ens.length = 5 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact Invariants.Clauses.tip20.transfer_from_ens_0 args arrs s hok
  | 1, _ => exact Invariants.Clauses.tip20.transfer_from_ens_1 args arrs s hok
  | 2, _ => exact tip20_transfer_from_ens_2 args arrs s hok
  | 3, _ => exact tip20_transfer_from_ens_3 args arrs s hok
  | 4, _ => exact Invariants.Clauses.tip20.transfer_from_ens_4 args arrs s hok
  | _ + 5, h => exact absurd h (by omega)

/-- tip20.tl transfer_from_with_memo: all 5 ensures clauses and modifies. -/
theorem tip20_transfer_from_with_memo_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20.getD 3 default) s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[3] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20.transfer_from_with_memo_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20.getD 3 default).ens.length = 5 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact Invariants.Clauses.tip20.transfer_from_with_memo_ens_0 args arrs s hok
  | 1, _ => exact Invariants.Clauses.tip20.transfer_from_with_memo_ens_1 args arrs s hok
  | 2, _ => exact tip20_transfer_from_with_memo_ens_2 args arrs s hok
  | 3, _ => exact tip20_transfer_from_with_memo_ens_3 args arrs s hok
  | 4, _ => exact Invariants.Clauses.tip20.transfer_from_with_memo_ens_4 args arrs s hok
  | _ + 5, h => exact absurd h (by omega)

/-- tip20.tl approve: its ensures clause and modifies. -/
theorem tip20_approve_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20 Ledger.Specs.tip20.ops[4] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20.getD 4 default) s (step Ledger.Specs.tip20 Ledger.Specs.tip20.ops[4] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20.approve_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20.getD 4 default).ens.length = 1 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact Invariants.Clauses.tip20.approve_ens_0 args arrs s hok
  | _ + 1, h => exact absurd h (by omega)

/-- tip20_core.tl transfer: all 3 ensures clauses and modifies. -/
theorem core_transfer_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20_core.getD 0 default) s (step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[0] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20_core.transfer_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20_core.getD 0 default).ens.length = 3 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact core_transfer_ens_0 args arrs s hok
  | 1, _ => exact core_transfer_ens_1 args arrs s hok
  | 2, _ => exact Invariants.Clauses.tip20_core.transfer_ens_2 args arrs s hok
  | _ + 3, h => exact absurd h (by omega)

/-- tip20_core.tl approve: its ensures clause and modifies. -/
theorem core_approve_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[3] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20_core.getD 3 default) s (step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[3] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20_core.approve_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20_core.getD 3 default).ens.length = 1 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact Invariants.Clauses.tip20_core.approve_ens_0 args arrs s hok
  | _ + 1, h => exact absurd h (by omega)

/-- tip20_core.tl transfer_from: all 5 ensures clauses and modifies. -/
theorem core_transfer_from_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20_core.getD 4 default) s (step Ledger.Specs.tip20_core Ledger.Specs.tip20_core.ops[4] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20_core.transfer_from_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20_core.getD 4 default).ens.length = 5 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact core_transfer_from_ens_0 args arrs s hok
  | 1, _ => exact core_transfer_from_ens_1 args arrs s hok
  | 2, _ => exact Invariants.Clauses.tip20_core.transfer_from_ens_2 args arrs s hok
  | 3, _ => exact Invariants.Clauses.tip20_core.transfer_from_ens_3 args arrs s hok
  | 4, _ => exact Invariants.Clauses.tip20_core.transfer_from_ens_4 args arrs s hok
  | _ + 5, h => exact absurd h (by omega)

/-- tip20_node.tl approve: its ensures clause and modifies. -/
theorem node_approve_all (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (hok : (runOp Ledger.Specs.tip20_node Ledger.Specs.tip20_node.ops[20] args arrs s).1 = .ok) :
    AllHold (Ledger.Clauses.tip20_node.getD 20 default) s (step Ledger.Specs.tip20_node Ledger.Specs.tip20_node.ops[20] args arrs s) args := by
  refine ⟨all_ens_of_getD fun i hi => ?_, Invariants.Clauses.tip20_node.approve_modifies args arrs s⟩
  have hl : (Ledger.Clauses.tip20_node.getD 20 default).ens.length = 1 := by decide +kernel
  rw [hl] at hi
  match i, hi with
  | 0, _ => exact Invariants.Clauses.tip20_node.approve_ens_0 args arrs s hok
  | _ + 1, h => exact absurd h (by omega)

/-- The clause sets above are the whole of each op's clauses: the bridge
skipped none of them (no read(..) goal or unread form), and each index
names the op it should. -/
theorem clauses_stated :
    (Ledger.Clauses.tip20.getD 0 default).op = "transfer" ∧ (Ledger.Clauses.tip20.getD 0 default).skipped = [] ∧
    (Ledger.Clauses.tip20.getD 1 default).op = "transfer_with_memo" ∧ (Ledger.Clauses.tip20.getD 1 default).skipped = [] ∧
    (Ledger.Clauses.tip20.getD 2 default).op = "transfer_from" ∧ (Ledger.Clauses.tip20.getD 2 default).skipped = [] ∧
    (Ledger.Clauses.tip20.getD 3 default).op = "transfer_from_with_memo" ∧ (Ledger.Clauses.tip20.getD 3 default).skipped = [] ∧
    (Ledger.Clauses.tip20.getD 4 default).op = "approve" ∧ (Ledger.Clauses.tip20.getD 4 default).skipped = [] ∧
    (Ledger.Clauses.tip20_core.getD 0 default).op = "transfer" ∧ (Ledger.Clauses.tip20_core.getD 0 default).skipped = [] ∧
    (Ledger.Clauses.tip20_core.getD 3 default).op = "approve" ∧ (Ledger.Clauses.tip20_core.getD 3 default).skipped = [] ∧
    (Ledger.Clauses.tip20_core.getD 4 default).op = "transfer_from" ∧ (Ledger.Clauses.tip20_core.getD 4 default).skipped = [] ∧
    (Ledger.Clauses.tip20_node.getD 20 default).op = "approve" ∧ (Ledger.Clauses.tip20_node.getD 20 default).skipped = [] ∧
    Ledger.Specs.tip20.ops[0].name = "transfer" ∧ Ledger.Specs.tip20.ops[1].name = "transfer_with_memo" ∧
    Ledger.Specs.tip20.ops[2].name = "transfer_from" ∧ Ledger.Specs.tip20.ops[3].name = "transfer_from_with_memo" ∧
    Ledger.Specs.tip20.ops[4].name = "approve" ∧ Ledger.Specs.tip20_core.ops[0].name = "transfer" ∧
    Ledger.Specs.tip20_core.ops[3].name = "approve" ∧ Ledger.Specs.tip20_core.ops[4].name = "transfer_from" ∧
    Ledger.Specs.tip20_node.ops[20].name = "approve" := by
  decide +kernel

end Invariants.Tip20.Clauses

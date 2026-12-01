/-
  gen0's code meets the TIP-20 ops' whole specification: refinement
  (Gen0/Transfer.lean, Gen0/TransferFrom.lean, Gen0/Approve.lean,
  Gen0/T20N/Flags.lean) composed with every ensures and modifies clause
  (Invariants/Tip20/Clauses.lean).

  For tlg_tip20_core_transfer, tlg_tip20_core_transfer_from,
  tlg_tip20_core_approve (examples/tip20_core.tl) and tlg_tip20_node_approve
  (tip20_node), under exactly the refines theorem's hypotheses, the call
  returns ret and changes only memory and the carry, and either
  - ret = 0 and the memory represents a store S' where every ensures clause
    of the op and its modifies clause hold from S to S', with the 32-byte
    words at a as the op's arguments; or
  - ret ≠ 0 and the spec stopped: on a revert ret is that error's number
    and the memory still represents S; on a u256 fault ret is LR_FAULT
    (the caller rolls the op back).
  And ret = 0 exactly when the op's requires hold and its arithmetic fits
  u256 (written out per op below).
-/
import Gen0.Transfer
import Gen0.TransferFrom
import Gen0.Approve
import Gen0.T20N.Flags
import Invariants.Tip20.Clauses

set_option linter.unusedSimpArgs false

namespace Gen0.Spec
open Tl0
open Invariants.Tip20.Clauses (AllHold)

/-- An outcome r of the ledger run from S, as a return value ret and memory m show it
(Gen0.Matches and Gen0.T20N.Matches, for the store relation Rel and error numbering ec). -/
def MatchesG (Rel : Mem → Ledger.Store → Prop) (ec : String → Option Word) (S : Ledger.Store)
    (r : Ledger.Outcome × Ledger.Store) (ret : Word) (m : Mem) : Prop :=
  match r with
  | (.ok, S') => ret = 0 ∧ Rel m S'
  | (.stop (.revert n), _) => ec n = some ret ∧ Rel m S
  | (.stop .overflow, _) => ret = LR_FAULT
  | (.stop .underflow, _) => ret = LR_FAULT
  | (.stop .divzero, _) => False

theorem matches_core {E : Env} {O : Nat → Prop} (H : Gen0.Host E O) {S : Ledger.Store} {r : Ledger.Outcome × Ledger.Store}
    {ret : Word} {m : Mem} (h : Gen0.Matches H S r ret m) : MatchesG H.Rel Gen0.errCode S r ret m := by
  rcases r with ⟨_ | (_ | _ | _ | _), _⟩ <;> exact h

theorem matches_node {E : Env} {O : Nat → Prop} (H : Gen0.T20N.Host E O) {S : Ledger.Store}
    {r : Ledger.Outcome × Ledger.Store} {ret : Word} {m : Mem} (h : Gen0.T20N.Matches H S r ret m) :
    MatchesG H.Rel Gen0.T20N.errCode S r ret m := by
  rcases r with ⟨_ | (_ | _ | _ | _), _⟩ <;> exact h

theorem errCode_ne_zero {n : String} {w : Word} (h : Gen0.errCode n = some w) : w ≠ 0 := by
  unfold Gen0.errCode at h
  split at h <;> (try cases h) <;> decide

theorem node_errCode_ne_zero {n : String} {w : Word} (h : Gen0.T20N.errCode n = some w) : w ≠ 0 := by
  unfold Gen0.T20N.errCode at h
  split at h <;> (try cases h) <;> decide

theorem LR_FAULT_ne_zero : LR_FAULT ≠ 0 := by decide

/-- The spec's whole word on the call: what the module docstring says, for clause set c,
arguments args, the ledger outcome r from S and the op's success condition Req. -/
def SpecPost (Rel : Mem → Ledger.Store → Prop) (ec : String → Option Word) (σ : State) (S : Ledger.Store)
    (c : Ledger.OpClauses) (args : Nat → Nat) (r : Ledger.Outcome × Ledger.Store) (Req : Prop) : Post Word :=
  fun o τ => ∃ ret m cy, o = .ok ret ∧ τ = { σ with mem := m, carry := cy } ∧
    ((ret = 0 ∧ ∃ S', Rel m S' ∧ AllHold c S S' args) ∨
     (ret ≠ 0 ∧ ((∃ n, r.1 = .stop (.revert n) ∧ ec n = some ret ∧ Rel m S) ∨
                 (ret = LR_FAULT ∧ (r.1 = .stop .overflow ∨ r.1 = .stop .underflow))))) ∧
    (ret = 0 ↔ Req)

theorem specPost_of {Rel : Mem → Ledger.Store → Prop} {ec : String → Option Word} (hec : ∀ n w, ec n = some w → w ≠ 0)
    {σ : State} {S : Ledger.Store} {c : Ledger.OpClauses} {args : Nat → Nat} {r : Ledger.Outcome × Ledger.Store}
    {Req : Prop} (hall : r.1 = .ok → AllHold c S r.2 args) (hreq : r.1 = .ok ↔ Req)
    {o : Out Word} {τ : State} {ret : Word} {m : Mem} {cy : Bool}
    (ho : o = .ok ret) (hτ : τ = { σ with mem := m, carry := cy }) (hM : MatchesG Rel ec S r ret m) :
    SpecPost Rel ec σ S c args r Req o τ := by
  refine ⟨ret, m, cy, ho, hτ, ?_⟩
  rcases r with ⟨_ | (n | _ | _ | _), S1⟩
  · obtain ⟨h0, hR⟩ := hM
    exact ⟨Or.inl ⟨h0, S1, hR, hall rfl⟩, iff_of_true h0 (hreq.1 rfl)⟩
  · obtain ⟨hn, hR⟩ := hM
    have h0 := hec n ret hn
    exact ⟨Or.inr ⟨h0, Or.inl ⟨n, rfl, hn, hR⟩⟩,
      iff_of_false h0 fun hq => absurd (hreq.2 hq) (by simp)⟩
  · have h0 : ret ≠ 0 := by rw [hM]; exact LR_FAULT_ne_zero
    exact ⟨Or.inr ⟨h0, Or.inr ⟨hM, Or.inl rfl⟩⟩, iff_of_false h0 fun hq => absurd (hreq.2 hq) (by simp)⟩
  · have h0 : ret ≠ 0 := by rw [hM]; exact LR_FAULT_ne_zero
    exact ⟨Or.inr ⟨h0, Or.inr ⟨hM, Or.inr rfl⟩⟩, iff_of_false h0 fun hq => absurd (hreq.2 hq) (by simp)⟩
  · exact hM.elim

theorem opTransfer_ops : opTransfer = Ledger.Specs.tip20_core.ops[0] := rfl
theorem opTransferFrom_ops : opTransferFrom = Ledger.Specs.tip20_core.ops[4] := rfl
theorem opApprove_ops : opApprove = Ledger.Specs.tip20_core.ops[3] := rfl
theorem op_approve_ops : Gen0.T20N.op_approve = Ledger.Specs.tip20_node.ops[20] := rfl

/-- tip20_core's approve always completes. -/
theorem core_approve_ok (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    (Ledger.runOp Ledger.Specs.tip20_core opApprove args arrs S).1 = .ok := by
  rw [approve_run]; rfl

/-- tip20_node's approve always completes. -/
theorem node_approve_ok (args : Nat → Nat) (arrs : Nat → List Nat) (S : Ledger.Store) :
    (Ledger.runOp Ledger.Specs.tip20_node Gen0.T20N.op_approve args arrs S).1 = .ok := by
  simp only [Ledger.runOp, Gen0.T20N.op_approve, Ledger.execB, Ledger.execS, Ledger.evalCond, Ledger.Ctx.eval,
    Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds, Gen0.T20N.u128_tip20_node, Ledger.W256,
    bind, Except.bind, Bool.false_and, Bool.false_eq_true, ite_false]

/-- tlg_tip20_core_transfer(a) meets transfer's whole spec (examples/tip20_core.tl): ret = 0 exactly
when to is not an invalid recipient, amount <= balance[from] and the credit fits u256, and then every
ensures clause and the modifies clause hold of the new store. -/
theorem transfer_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb a.toNat 96)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 96) (hdisj : a.toNat + 96 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    let args := argv σ.mem a.toNat
    Wp E (.call "tlg_tip20_core_transfer" [a]) σ
      (SpecPost H.Rel errCode σ S (Ledger.Clauses.tip20_core.getD 0 default) args
        (Ledger.runOp Ledger.Specs.tip20_core opTransfer args arrs S)
        (S.get (4, args 1, 0) = 0 ∧ args 2 ≤ S.get (0, args 0, 0) ∧
          (S.set (0, args 0, 0) (S.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2 < Ledger.W256)) := by
  intro args
  refine (transfer_refines M H σ S arrs ha hdisj hz hR hdep).mono ?_
  rintro o τ ⟨ret, m, cy, ho, hτ, hM⟩
  rw [opTransfer_ops] at hM ⊢
  exact specPost_of (fun _ _ => errCode_ne_zero) (Invariants.Tip20.Clauses.core_transfer_all args arrs S)
    (Invariants.Tip20.Clauses.core_transfer args arrs S).1 ho hτ (matches_core H hM)

/-- tlg_tip20_core_transfer_from(a) meets transfer_from's whole spec (examples/tip20_core.tl): ret = 0
exactly when to is not an invalid recipient, amount <= allowance[from][spender], amount <= balance[from]
and the credit fits u256, and then every ensures clause and the modifies clause hold of the new store. -/
theorem transfer_from_spec {E : Env} (M : Mod E) {a : Word} (H : Host E (Own M.wb a.toNat 128)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat)
    (ha : InData E a.toNat 128) (hdisj : a.toNat + 128 ≤ M.wb ∨ M.wb + 1152 ≤ a.toNat)
    (hz : W σ.mem M.wb = 0) (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    let args := argv σ.mem a.toNat
    let A := if S.get (1, args 1, args 0) = Invariants.Tip20.MAX_U256 then S
      else S.set (1, args 1, args 0) (S.get (1, args 1, args 0) - args 3)
    let B := A.set (0, args 1, 0) (S.get (0, args 1, 0) - args 3)
    Wp E (.call "tlg_tip20_core_transfer_from" [a]) σ
      (SpecPost H.Rel errCode σ S (Ledger.Clauses.tip20_core.getD 4 default) args
        (Ledger.runOp Ledger.Specs.tip20_core opTransferFrom args arrs S)
        (S.get (4, args 2, 0) = 0 ∧ args 3 ≤ S.get (1, args 1, args 0) ∧ args 3 ≤ S.get (0, args 1, 0) ∧
          B.get (0, args 2, 0) + args 3 < Ledger.W256)) := by
  intro args A B
  refine (transfer_from_refines M H σ S arrs ha hdisj hz hR hdep).mono ?_
  rintro o τ ⟨ret, m, cy, ho, hτ, hM⟩
  rw [opTransferFrom_ops] at hM ⊢
  exact specPost_of (fun _ _ => errCode_ne_zero) (Invariants.Tip20.Clauses.core_transfer_from_all args arrs S)
    (Invariants.Tip20.Clauses.core_transfer_from args arrs S).1 ho hτ (matches_core H hM)

/-- tlg_tip20_core_approve(a) meets approve's whole spec (examples/tip20_core.tl): it always
returns 0 (approve has no requires), and its ensures clause and modifies clause hold. -/
theorem approve_spec {E : Env} (M : ModC E) {a : Word} (H : Host E (Own M.wb a.toNat 96)) (σ : State)
    (S : Ledger.Store) (arrs : Nat → List Nat) (ha : InData E a.toNat 96)
    (hR : H.Rel σ.mem S) (hdep : σ.depth + 3 ≤ maxDepth) :
    let args := argv σ.mem a.toNat
    Wp E (.call "tlg_tip20_core_approve" [a]) σ
      (SpecPost H.Rel errCode σ S (Ledger.Clauses.tip20_core.getD 3 default) args
        (Ledger.runOp Ledger.Specs.tip20_core opApprove args arrs S) True) := by
  intro args
  refine (approve_refines M H σ S arrs ha hR hdep).mono ?_
  rintro o τ ⟨ret, m, cy, ho, hτ, hM⟩
  have hok := core_approve_ok args arrs S
  rw [opApprove_ops] at hM hok ⊢
  exact specPost_of (fun _ _ => errCode_ne_zero) (Invariants.Tip20.Clauses.core_approve_all args arrs S)
    (iff_of_true hok trivial) ho hτ (matches_core H hM)

/-- tlg_tip20_node_approve(a) meets tip20_node's approve spec: it always returns 0, and its
ensures clause and modifies clause hold. -/
theorem node_approve_spec {E : Env} (M : Gen0.T20N.Mod E) (F : Gen0.T20N.Fns E) {a : Word}
    (H : Gen0.T20N.Host E (Gen0.T20N.Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Gen0.T20N.Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Gen0.T20N.Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 6 ≤ maxDepth) :
    let args := argv σ.mem a.toNat
    Wp E (.call "tlg_tip20_node_approve" [a]) σ
      (SpecPost H.Rel Gen0.T20N.errCode σ S (Ledger.Clauses.tip20_node.getD 20 default) args
        (Ledger.runOp Ledger.Specs.tip20_node Gen0.T20N.op_approve args arrs S) True) := by
  intro args
  refine (Gen0.T20N.approve_refines M F H σ S arrs hA hz hI hR hdep).mono ?_
  rintro o τ ⟨ret, m, cy, ho, hτ, hM⟩
  have hok := node_approve_ok args arrs S
  rw [op_approve_ops] at hM hok ⊢
  exact specPost_of (fun _ _ => node_errCode_ne_zero) (Invariants.Tip20.Clauses.node_approve_all args arrs S)
    (iff_of_true hok trivial) ho hτ (matches_node H hM)

end Gen0.Spec

/-
  gen0's dispatcher tlg_nonce_call(op, a) refines the ledger's run of
  nonce's op number op (the spec's order, which gen0's O_ constants
  follow): for op < 3 it is that op's refinement theorem, for any other op
  it returns LR_FAULT and changes nothing.
-/
import Gen0.Nonce.Ops

set_option linter.unusedSimpArgs false
set_option maxHeartbeats 1000000

namespace Gen0.Nonce
open Tl0

/-- What tlg_nonce_call(op, a) leaves: the spec's op number op run from S, or LR_FAULT and
nothing changed for a number past the spec's ops. -/
def CallPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store) (op : Nat)
    (args : Nat → Nat) (arrs : Nat → List Nat) : Post Word :=
  match Ledger.Specs.nonce.ops[op]? with
  | some o => OpPost H σ S (Ledger.runOp Ledger.Specs.nonce o args arrs S)
  | none => fun r τ => r = .ok Gen0.LR_FAULT ∧ τ = σ

theorem call_refines {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_nonce_call" [op, a]) σ (CallPost H σ S op.toNat (argv σ.mem a.toNat) arrs) := by
  apply sx_call F.call rfl (by omega)
  simp only [g0_tlg_nonce_call]
  rcases (by omega : op.toNat = 0 ∨ op.toNat = 1 ∨ op.toNat = 2 ∨
    3 ≤ op.toNat) with h | h | h | h
  · obtain rfl : op = 0#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_increment_nonce_eq]
    iterate 1 sx_step
    apply sx_ret_call'; sx_red
    refine (increment_nonce_refines M F H { σ with locals := [("a", a), ("op", 0#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 1#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_check_and_mark_expiring_nonce_eq]
    iterate 3 sx_step
    apply sx_ret_call'; sx_red
    refine (check_and_mark_expiring_nonce_refines M F H { σ with locals := [("a", a), ("op", 1#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 2#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_nonce_eq]
    iterate 5 sx_step
    apply sx_ret_call'; sx_red
    refine (get_nonce_refines M F H { σ with locals := [("a", a), ("op", 2#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · have hn : ∀ k : Nat, k < 3 → (op == BitVec.ofNat 64 k) = false := fun k hk => by
      simp only [beq_eq_false_iff_ne, ne_eq, BitVec.toNat_eq, BitVec.toNat_ofNat]; omega
    have e0 : (op == 0#64) = false := hn 0 (by omega)
    have e1 : (op == 1#64) = false := hn 1 (by omega)
    have e2 : (op == 2#64) = false := hn 2 (by omega)
    simp only [CallPost, ops_none _ h]
    iterate 3 (apply sx_ite'; sx_red; simp only [e0, e1, e2, Gen0.bool_ne_zero, Bool.false_eq_true,
      ite_false, ne_eq, not_true_eq_false, not_false_eq_true]; sx_step)
    sx_step
    rfl

end Gen0.Nonce

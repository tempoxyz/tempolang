/-
  gen0's dispatcher tlg_fee_manager_node_call(op, a) refines the ledger's run of
  fee_manager_node's op number op (the spec's order, which gen0's O_ constants
  follow): for op < 18 it is that op's refinement theorem, for any other op
  it returns LR_FAULT and changes nothing.
-/
import Gen0.FMN.Views
import Gen0.FMN.Setters
import Gen0.FMN.Amm
import Gen0.FMN.Rollback

set_option linter.unusedSimpArgs false
set_option maxHeartbeats 1000000

namespace Gen0.FMN
open Tl0

/-- What tlg_fee_manager_node_call(op, a) leaves: the spec's op number op run from S, or LR_FAULT and
nothing changed for a number past the spec's ops. -/
def CallPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store) (op : Nat)
    (args : Nat → Nat) (arrs : Nat → List Nat) : Post Word :=
  match Ledger.Specs.fee_manager_node.ops[op]? with
  | some o => if o.name ∈ ["burn", "mint"] then OpPostRB H σ (Ledger.runOp Ledger.Specs.fee_manager_node o args arrs S)
    else OpPost H σ S (Ledger.runOp Ledger.Specs.fee_manager_node o args arrs S)
  | none => fun r τ => r = .ok Gen0.LR_FAULT ∧ τ = σ

theorem call_refines {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_fee_manager_node_call" [op, a]) σ (CallPost H σ S op.toNat (argv σ.mem a.toNat) arrs) := by
  apply sx_call F.call rfl (by omega)
  simp only [g0_tlg_fee_manager_node_call]
  rcases (by omega : op.toNat = 0 ∨ op.toNat = 1 ∨ op.toNat = 2 ∨ op.toNat = 3 ∨ op.toNat = 4 ∨ op.toNat = 5 ∨ op.toNat = 6 ∨ op.toNat = 7 ∨ op.toNat = 8 ∨ op.toNat = 9 ∨ op.toNat = 10 ∨ op.toNat = 11 ∨ op.toNat = 12 ∨ op.toNat = 13 ∨ op.toNat = 14 ∨ op.toNat = 15 ∨ op.toNat = 16 ∨ op.toNat = 17 ∨
    18 ≤ op.toNat) with h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h
  · obtain rfl : op = 0#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_m_eq, op_m, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 1 sx_step
    apply sx_ret_call'; sx_red
    refine (m_refines M F H { σ with locals := [("a", a), ("op", 0#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 1#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_n_eq, op_n, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 3 sx_step
    apply sx_ret_call'; sx_red
    refine (n_refines M F H { σ with locals := [("a", a), ("op", 1#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 2#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_scale_eq, op_scale, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 5 sx_step
    apply sx_ret_call'; sx_red
    refine (scale_refines M F H { σ with locals := [("a", a), ("op", 2#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 3#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_min_liquidity_eq, op_min_liquidity, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 7 sx_step
    apply sx_ret_call'; sx_red
    refine (min_liquidity_refines M F H { σ with locals := [("a", a), ("op", 3#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 4#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_user_token_eq, op_user_token, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 9 sx_step
    apply sx_ret_call'; sx_red
    refine (user_token_refines M F H { σ with locals := [("a", a), ("op", 4#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 5#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_validator_token_eq, op_validator_token, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 11 sx_step
    apply sx_ret_call'; sx_red
    refine (validator_token_refines M F H { σ with locals := [("a", a), ("op", 5#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 6#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_collected_fee_eq, op_collected_fee, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 13 sx_step
    apply sx_ret_call'; sx_red
    refine (collected_fee_refines M F H { σ with locals := [("a", a), ("op", 6#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 7#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_pool_eq, op_pool, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 15 sx_step
    apply sx_ret_call'; sx_red
    refine (pool_refines M F H { σ with locals := [("a", a), ("op", 7#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 8#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_pool_id_eq, op_get_pool_id, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 17 sx_step
    apply sx_ret_call'; sx_red
    refine (get_pool_id_refines M F H { σ with locals := [("a", a), ("op", 8#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 9#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_pool_eq, op_get_pool, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 19 sx_step
    apply sx_ret_call'; sx_red
    refine (get_pool_refines M F H { σ with locals := [("a", a), ("op", 9#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 10#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_total_supply_eq, op_get_total_supply, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 21 sx_step
    apply sx_ret_call'; sx_red
    refine (get_total_supply_refines M F H { σ with locals := [("a", a), ("op", 10#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 11#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_liquidity_balance_eq, op_liquidity_balance, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 23 sx_step
    apply sx_ret_call'; sx_red
    refine (liquidity_balance_refines M F H { σ with locals := [("a", a), ("op", 11#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 12#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_set_user_token_eq, op_set_user_token, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 25 sx_step
    apply sx_ret_call'; sx_red
    refine (set_user_token_refines M F H { σ with locals := [("a", a), ("op", 12#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 13#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_set_validator_token_eq, op_set_validator_token, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 27 sx_step
    apply sx_ret_call'; sx_red
    refine (set_validator_token_refines M F H { σ with locals := [("a", a), ("op", 13#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 14#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_rebalance_swap_eq, op_rebalance_swap, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 29 sx_step
    apply sx_ret_call'; sx_red
    refine (rebalance_swap_refines M F H { σ with locals := [("a", a), ("op", 14#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 15#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_burn_eq, op_burn, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 31 sx_step
    apply sx_ret_call'; sx_red
    refine (burn_refines M F H { σ with locals := [("a", a), ("op", 15#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 16#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_mint_eq, op_mint, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 33 sx_step
    apply sx_ret_call'; sx_red
    refine (mint_refines M F H { σ with locals := [("a", a), ("op", 16#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 17#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_distribute_fees_eq, op_distribute_fees, List.mem_cons, List.mem_nil_iff, or_false, String.reduceEq, ite_true, ite_false, or_self, or_true]
    iterate 35 sx_step
    apply sx_ret_call'; sx_red
    refine (distribute_fees_refines M F H { σ with locals := [("a", a), ("op", 17#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · have hn : ∀ k : Nat, k < 18 → (op == BitVec.ofNat 64 k) = false := fun k hk => by
      simp only [beq_eq_false_iff_ne, ne_eq, BitVec.toNat_eq, BitVec.toNat_ofNat]; omega
    have e0 : (op == 0#64) = false := hn 0 (by omega)
    have e1 : (op == 1#64) = false := hn 1 (by omega)
    have e2 : (op == 2#64) = false := hn 2 (by omega)
    have e3 : (op == 3#64) = false := hn 3 (by omega)
    have e4 : (op == 4#64) = false := hn 4 (by omega)
    have e5 : (op == 5#64) = false := hn 5 (by omega)
    have e6 : (op == 6#64) = false := hn 6 (by omega)
    have e7 : (op == 7#64) = false := hn 7 (by omega)
    have e8 : (op == 8#64) = false := hn 8 (by omega)
    have e9 : (op == 9#64) = false := hn 9 (by omega)
    have e10 : (op == 10#64) = false := hn 10 (by omega)
    have e11 : (op == 11#64) = false := hn 11 (by omega)
    have e12 : (op == 12#64) = false := hn 12 (by omega)
    have e13 : (op == 13#64) = false := hn 13 (by omega)
    have e14 : (op == 14#64) = false := hn 14 (by omega)
    have e15 : (op == 15#64) = false := hn 15 (by omega)
    have e16 : (op == 16#64) = false := hn 16 (by omega)
    have e17 : (op == 17#64) = false := hn 17 (by omega)
    simp only [CallPost, ops_none _ h]
    iterate 18 (apply sx_ite'; sx_red; simp only [e0, e1, e2, e3, e4, e5, e6, e7, e8, e9, e10, e11, e12, e13, e14, e15, e16, e17, Gen0.bool_ne_zero, Bool.false_eq_true,
      ite_false, ne_eq, not_true_eq_false, not_false_eq_true]; sx_step)
    sx_step
    rfl

end Gen0.FMN

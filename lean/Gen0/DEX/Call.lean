/-
  gen0's dispatcher tlg_stablecoin_dex_node_call(op, a) refines the ledger's run of
  stablecoin_dex_node's op number op (the spec's order, which gen0's O_ constants
  follow): for op < 21 it is that op's refinement theorem, for any other op
  it returns LR_FAULT and changes nothing. get_tick_level (op 19) is covered
  where the spec's walk does not stop at its limits (hwalk; Gen0/DEX/TickLevel.lean).
-/
import Gen0.DEX.Views
import Gen0.DEX.Withdraw
import Gen0.DEX.Books
import Gen0.DEX.Ticks
import Gen0.DEX.Orders
import Gen0.DEX.TickLevel

set_option linter.unusedSimpArgs false
set_option maxHeartbeats 1000000

namespace Gen0.DEX
open Tl0

/-- What tlg_stablecoin_dex_node_call(op, a) leaves: the spec's op number op run from S, or LR_FAULT and
nothing changed for a number past the spec's ops. -/
def CallPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store) (op : Nat)
    (args : Nat → Nat) (arrs : Nat → List Nat) : Post Word :=
  match Ledger.Specs.stablecoin_dex_node.ops[op]? with
  | some o => if o.name ∈ ["book_index_for_key", "create_pair", "set_book_index", "get_order", "get_tick_level"] then OpPostRB H σ (Ledger.runOp Ledger.Specs.stablecoin_dex_node o args arrs S)
    else OpPost H σ S (Ledger.runOp Ledger.Specs.stablecoin_dex_node o args arrs S)
  | none => fun r τ => r = .ok Gen0.LR_FAULT ∧ τ = σ

theorem call_refines {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth)
    (hwalk : op.toNat = 19 → (Ledger.runOp Ledger.Specs.stablecoin_dex_node op_get_tick_level (argv σ.mem a.toNat) arrs S).1 ≠
      .stop (.revert "walk")) :
    Wp E (.call "tlg_stablecoin_dex_node_call" [op, a]) σ (CallPost H σ S op.toNat (argv σ.mem a.toNat) arrs) := by
  apply sx_call F.call rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_call]
  rcases (by omega : op.toNat = 0 ∨ op.toNat = 1 ∨ op.toNat = 2 ∨ op.toNat = 3 ∨ op.toNat = 4 ∨ op.toNat = 5 ∨ op.toNat = 6 ∨ op.toNat = 7 ∨ op.toNat = 8 ∨ op.toNat = 9 ∨ op.toNat = 10 ∨ op.toNat = 11 ∨ op.toNat = 12 ∨ op.toNat = 13 ∨ op.toNat = 14 ∨ op.toNat = 15 ∨ op.toNat = 16 ∨ op.toNat = 17 ∨ op.toNat = 18 ∨ op.toNat = 19 ∨ op.toNat = 20 ∨
    21 ≤ op.toNat) with h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h
  · obtain rfl : op = 0#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_min_tick_eq]
    rw [if_neg (by decide)]
    iterate 1 sx_step
    apply sx_ret_call'; sx_red
    refine (min_tick_refines M F H { σ with locals := [("a", a), ("op", 0#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 1#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_max_tick_eq]
    rw [if_neg (by decide)]
    iterate 3 sx_step
    apply sx_ret_call'; sx_red
    refine (max_tick_refines M F H { σ with locals := [("a", a), ("op", 1#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 2#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_tick_spacing_eq]
    rw [if_neg (by decide)]
    iterate 5 sx_step
    apply sx_ret_call'; sx_red
    refine (tick_spacing_refines M F H { σ with locals := [("a", a), ("op", 2#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 3#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_price_scale_eq]
    rw [if_neg (by decide)]
    iterate 7 sx_step
    apply sx_ret_call'; sx_red
    refine (price_scale_refines M F H { σ with locals := [("a", a), ("op", 3#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 4#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_min_order_amount_eq]
    rw [if_neg (by decide)]
    iterate 9 sx_step
    apply sx_ret_call'; sx_red
    refine (min_order_amount_refines M F H { σ with locals := [("a", a), ("op", 4#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 5#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_min_price_eq]
    rw [if_neg (by decide)]
    iterate 11 sx_step
    apply sx_ret_call'; sx_red
    refine (min_price_refines M F H { σ with locals := [("a", a), ("op", 5#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 6#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_max_price_eq]
    rw [if_neg (by decide)]
    iterate 13 sx_step
    apply sx_ret_call'; sx_red
    refine (max_price_refines M F H { σ with locals := [("a", a), ("op", 6#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 7#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_next_order_id_eq]
    rw [if_neg (by decide)]
    iterate 15 sx_step
    apply sx_ret_call'; sx_red
    refine (get_next_order_id_refines M F H { σ with locals := [("a", a), ("op", 7#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 8#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_balance_of_eq]
    rw [if_neg (by decide)]
    iterate 17 sx_step
    apply sx_ret_call'; sx_red
    refine (balance_of_refines M F H { σ with locals := [("a", a), ("op", 8#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 9#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_book_index_for_key_eq]
    rw [if_pos (by decide)]
    iterate 19 sx_step
    apply sx_ret_call'; sx_red
    refine (book_index_for_key_refines M F H { σ with locals := [("a", a), ("op", 9#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 10#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_book_key_for_index_eq]
    rw [if_neg (by decide)]
    iterate 21 sx_step
    apply sx_ret_call'; sx_red
    refine (book_key_for_index_refines M F H { σ with locals := [("a", a), ("op", 10#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 11#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_pair_key_eq]
    rw [if_neg (by decide)]
    iterate 23 sx_step
    apply sx_ret_call'; sx_red
    refine (pair_key_refines M F H { σ with locals := [("a", a), ("op", 11#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 12#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_create_pair_eq]
    rw [if_pos (by decide)]
    iterate 25 sx_step
    apply sx_ret_call'; sx_red
    refine (create_pair_refines M F H { σ with locals := [("a", a), ("op", 12#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 13#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_set_book_index_eq]
    rw [if_pos (by decide)]
    iterate 27 sx_step
    apply sx_ret_call'; sx_red
    refine (set_book_index_refines M F H { σ with locals := [("a", a), ("op", 13#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 14#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_books_eq]
    rw [if_neg (by decide)]
    iterate 29 sx_step
    apply sx_ret_call'; sx_red
    refine (books_refines M F H { σ with locals := [("a", a), ("op", 14#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 15#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_tick_to_price_eq]
    rw [if_neg (by decide)]
    iterate 31 sx_step
    apply sx_ret_call'; sx_red
    refine (tick_to_price_refines M F H { σ with locals := [("a", a), ("op", 15#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 16#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_price_to_tick_eq]
    rw [if_neg (by decide)]
    iterate 33 sx_step
    apply sx_ret_call'; sx_red
    have hP := price_to_tick_refines M F H { σ with locals := [("a", a), ("op", 16#64)], depth := σ.depth + 1 } S arrs
      hA hz hI hR (by omega)
    dsimp only at hP
    generalize Ledger.runOp Ledger.Specs.stablecoin_dex_node op_price_to_tick (argv σ.mem a.toNat) arrs S = R at hP ⊢
    refine hP.mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 17#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_storage_credits_of_eq]
    rw [if_neg (by decide)]
    iterate 35 sx_step
    apply sx_ret_call'; sx_red
    refine (storage_credits_of_refines M F H { σ with locals := [("a", a), ("op", 17#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 18#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_order_eq]
    rw [if_pos (by decide)]
    iterate 37 sx_step
    apply sx_ret_call'; sx_red
    refine (get_order_refines M F H { σ with locals := [("a", a), ("op", 18#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 19#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_tick_level_eq]
    rw [if_pos (by decide)]
    iterate 39 sx_step
    apply sx_ret_call'; sx_red
    refine (get_tick_level_refines M F H { σ with locals := [("a", a), ("op", 19#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega) (hwalk rfl)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 20#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_withdraw_eq]
    rw [if_neg (by decide)]
    iterate 41 sx_step
    apply sx_ret_call'; sx_red
    refine (withdraw_refines M F H { σ with locals := [("a", a), ("op", 20#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · have hn : ∀ k : Nat, k < 21 → (op == BitVec.ofNat 64 k) = false := fun k hk => by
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
    have e18 : (op == 18#64) = false := hn 18 (by omega)
    have e19 : (op == 19#64) = false := hn 19 (by omega)
    have e20 : (op == 20#64) = false := hn 20 (by omega)
    simp only [CallPost, ops_none _ h]
    iterate 21 (apply sx_ite'; sx_red; simp only [e0, e1, e2, e3, e4, e5, e6, e7, e8, e9, e10, e11, e12, e13, e14, e15, e16, e17, e18, e19, e20, Gen0.bool_ne_zero, Bool.false_eq_true,
      ite_false, ne_eq, not_true_eq_false, not_false_eq_true]; sx_step)
    sx_step
    rfl

end Gen0.DEX

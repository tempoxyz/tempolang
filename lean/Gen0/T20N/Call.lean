/-
  gen0's dispatcher tlg_tip20_node_call(op, a) refines the ledger's run of
  tip20_node's op number op (the spec's order, which gen0's O_ constants
  follow): for op < 34 it is that op's refinement theorem, for any other op
  it returns LR_FAULT and changes nothing.
-/
import Gen0.T20N.Views
import Gen0.T20N.Views2
import Gen0.T20N.Flags
import Gen0.T20N.Admin
import Gen0.T20N.Arith

set_option linter.unusedSimpArgs false
set_option maxHeartbeats 1000000

namespace Gen0.T20N
open Tl0

/-- What tlg_tip20_node_call(op, a) leaves: the spec's op number op run from S, or LR_FAULT and
nothing changed for a number past the spec's ops. -/
def CallPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store) (op : Nat)
    (args : Nat → Nat) (arrs : Nat → List Nat) : Post Word :=
  match Ledger.Specs.tip20_node.ops[op]? with
  | some o => OpPost H σ S (Ledger.runOp Ledger.Specs.tip20_node o args arrs S)
  | none => fun r τ => r = .ok Gen0.LR_FAULT ∧ τ = σ

theorem call_refines {E : Env} (M : Mod E) (F : Fns E) {op a : Word} (H : Host E (Own M.wb M.fl a.toNat))
    (σ : State) (S : Ledger.Store) (arrs : Nat → List Nat) (hA : Args M a.toNat)
    (hz : W σ.mem M.wb = 0) (hI : Init M σ.mem) (hR : H.Rel σ.mem S) (hdep : σ.depth + 7 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_call" [op, a]) σ (CallPost H σ S op.toNat (argv σ.mem a.toNat) arrs) := by
  apply sx_call F.call rfl (by omega)
  simp only [g0_tlg_tip20_node_call]
  rcases (by omega : op.toNat = 0 ∨ op.toNat = 1 ∨ op.toNat = 2 ∨ op.toNat = 3 ∨ op.toNat = 4 ∨ op.toNat = 5 ∨ op.toNat = 6 ∨ op.toNat = 7 ∨ op.toNat = 8 ∨ op.toNat = 9 ∨ op.toNat = 10 ∨ op.toNat = 11 ∨ op.toNat = 12 ∨ op.toNat = 13 ∨ op.toNat = 14 ∨ op.toNat = 15 ∨ op.toNat = 16 ∨ op.toNat = 17 ∨ op.toNat = 18 ∨ op.toNat = 19 ∨ op.toNat = 20 ∨ op.toNat = 21 ∨ op.toNat = 22 ∨ op.toNat = 23 ∨ op.toNat = 24 ∨ op.toNat = 25 ∨ op.toNat = 26 ∨ op.toNat = 27 ∨ op.toNat = 28 ∨ op.toNat = 29 ∨ op.toNat = 30 ∨ op.toNat = 31 ∨ op.toNat = 32 ∨ op.toNat = 33 ∨
    34 ≤ op.toNat) with h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h | h
  · obtain rfl : op = 0#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_balance_of_eq]
    iterate 1 sx_step
    apply sx_ret_call'; sx_red
    refine (balance_of_refines M F H { σ with locals := [("a", a), ("op", 0#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 1#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_allowance_of_eq]
    iterate 3 sx_step
    apply sx_ret_call'; sx_red
    refine (allowance_of_refines M F H { σ with locals := [("a", a), ("op", 1#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 2#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_total_supply_eq]
    iterate 5 sx_step
    apply sx_ret_call'; sx_red
    refine (get_total_supply_refines M F H { σ with locals := [("a", a), ("op", 2#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 3#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_supply_cap_eq]
    iterate 7 sx_step
    apply sx_ret_call'; sx_red
    refine (get_supply_cap_refines M F H { σ with locals := [("a", a), ("op", 3#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 4#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_is_paused_eq]
    iterate 9 sx_step
    apply sx_ret_call'; sx_red
    refine (is_paused_refines M F H { σ with locals := [("a", a), ("op", 4#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 5#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_decimals_eq]
    iterate 11 sx_step
    apply sx_ret_call'; sx_red
    refine (decimals_refines M F H { σ with locals := [("a", a), ("op", 5#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 6#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_quote_token_eq]
    iterate 13 sx_step
    apply sx_ret_call'; sx_red
    refine (quote_token_refines M F H { σ with locals := [("a", a), ("op", 6#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 7#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_next_quote_token_eq]
    iterate 15 sx_step
    apply sx_ret_call'; sx_red
    refine (next_quote_token_refines M F H { σ with locals := [("a", a), ("op", 7#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 8#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_nonces_eq]
    iterate 17 sx_step
    apply sx_ret_call'; sx_red
    refine (nonces_refines M F H { σ with locals := [("a", a), ("op", 8#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 9#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_has_role_eq]
    iterate 19 sx_step
    apply sx_ret_call'; sx_red
    refine (has_role_refines M F H { σ with locals := [("a", a), ("op", 9#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 10#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_role_admin_eq]
    iterate 21 sx_step
    apply sx_ret_call'; sx_red
    refine (get_role_admin_refines M F H { σ with locals := [("a", a), ("op", 10#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 11#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_pause_role_eq]
    iterate 23 sx_step
    apply sx_ret_call'; sx_red
    refine (pause_role_refines M F H { σ with locals := [("a", a), ("op", 11#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 12#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_unpause_role_eq]
    iterate 25 sx_step
    apply sx_ret_call'; sx_red
    refine (unpause_role_refines M F H { σ with locals := [("a", a), ("op", 12#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 13#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_issuer_role_eq]
    iterate 27 sx_step
    apply sx_ret_call'; sx_red
    refine (issuer_role_refines M F H { σ with locals := [("a", a), ("op", 13#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 14#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_burn_blocked_role_eq]
    iterate 29 sx_step
    apply sx_ret_call'; sx_red
    refine (burn_blocked_role_refines M F H { σ with locals := [("a", a), ("op", 14#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 15#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_burn_at_role_eq]
    iterate 31 sx_step
    apply sx_ret_call'; sx_red
    refine (burn_at_role_refines M F H { σ with locals := [("a", a), ("op", 15#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 16#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_global_reward_per_token_eq]
    iterate 33 sx_step
    apply sx_ret_call'; sx_red
    refine (get_global_reward_per_token_refines M F H { σ with locals := [("a", a), ("op", 16#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 17#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_opted_in_supply_eq]
    iterate 35 sx_step
    apply sx_ret_call'; sx_red
    refine (get_opted_in_supply_refines M F H { σ with locals := [("a", a), ("op", 17#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 18#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_user_reward_info_eq]
    iterate 37 sx_step
    apply sx_ret_call'; sx_red
    refine (user_reward_info_refines M F H { σ with locals := [("a", a), ("op", 18#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 19#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_get_pending_rewards_eq]
    iterate 39 sx_step
    apply sx_ret_call'; sx_red
    refine (get_pending_rewards_refines M F H { σ with locals := [("a", a), ("op", 19#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 20#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_approve_eq]
    iterate 41 sx_step
    apply sx_ret_call'; sx_red
    refine (approve_refines M F H { σ with locals := [("a", a), ("op", 20#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 21#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_transfer_policy_id_eq]
    iterate 43 sx_step
    apply sx_ret_call'; sx_red
    refine (transfer_policy_id_refines M F H { σ with locals := [("a", a), ("op", 21#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 22#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_transfer_eq]
    iterate 45 sx_step
    apply sx_ret_call'; sx_red
    refine (transfer_refines M F H { σ with locals := [("a", a), ("op", 22#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 23#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_mint_eq]
    iterate 47 sx_step
    apply sx_ret_call'; sx_red
    refine (mint_refines M F H { σ with locals := [("a", a), ("op", 23#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 24#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_burn_eq]
    iterate 49 sx_step
    apply sx_ret_call'; sx_red
    refine (burn_refines M F H { σ with locals := [("a", a), ("op", 24#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 25#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_burn_from_eq]
    iterate 51 sx_step
    apply sx_ret_call'; sx_red
    refine (burn_from_refines M F H { σ with locals := [("a", a), ("op", 25#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 26#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_set_role_eq]
    iterate 53 sx_step
    apply sx_ret_call'; sx_red
    refine (set_role_refines M F H { σ with locals := [("a", a), ("op", 26#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 27#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_renounce_role_eq]
    iterate 55 sx_step
    apply sx_ret_call'; sx_red
    refine (renounce_role_refines M F H { σ with locals := [("a", a), ("op", 27#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 28#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_set_role_admin_eq]
    iterate 57 sx_step
    apply sx_ret_call'; sx_red
    refine (set_role_admin_refines M F H { σ with locals := [("a", a), ("op", 28#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 29#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_pause_eq]
    iterate 59 sx_step
    apply sx_ret_call'; sx_red
    refine (pause_refines M F H { σ with locals := [("a", a), ("op", 29#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 30#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_unpause_eq]
    iterate 61 sx_step
    apply sx_ret_call'; sx_red
    refine (unpause_refines M F H { σ with locals := [("a", a), ("op", 30#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 31#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_set_supply_cap_eq]
    iterate 63 sx_step
    apply sx_ret_call'; sx_red
    refine (set_supply_cap_refines M F H { σ with locals := [("a", a), ("op", 31#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 32#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_change_policy_eq]
    iterate 65 sx_step
    apply sx_ret_call'; sx_red
    refine (change_policy_refines M F H { σ with locals := [("a", a), ("op", 32#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · obtain rfl : op = 33#64 := BitVec.eq_of_toNat_eq h
    simp only [CallPost, BitVec.reduceToNat, op_set_next_quote_eq]
    iterate 67 sx_step
    apply sx_ret_call'; sx_red
    refine (set_next_quote_refines M F H { σ with locals := [("a", a), ("op", 33#64)], depth := σ.depth + 1 } S arrs hA hz hI hR
      (by omega)).mono ?_
    rintro o τ ⟨ret, m, c, rfl, rfl, hM⟩
    exact ⟨ret, m, c, rfl, rfl, hM⟩
  · have hn : ∀ k : Nat, k < 34 → (op == BitVec.ofNat 64 k) = false := fun k hk => by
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
    have e21 : (op == 21#64) = false := hn 21 (by omega)
    have e22 : (op == 22#64) = false := hn 22 (by omega)
    have e23 : (op == 23#64) = false := hn 23 (by omega)
    have e24 : (op == 24#64) = false := hn 24 (by omega)
    have e25 : (op == 25#64) = false := hn 25 (by omega)
    have e26 : (op == 26#64) = false := hn 26 (by omega)
    have e27 : (op == 27#64) = false := hn 27 (by omega)
    have e28 : (op == 28#64) = false := hn 28 (by omega)
    have e29 : (op == 29#64) = false := hn 29 (by omega)
    have e30 : (op == 30#64) = false := hn 30 (by omega)
    have e31 : (op == 31#64) = false := hn 31 (by omega)
    have e32 : (op == 32#64) = false := hn 32 (by omega)
    have e33 : (op == 33#64) = false := hn 33 (by omega)
    simp only [CallPost, ops_none _ h]
    iterate 34 (apply sx_ite'; sx_red; simp only [e0, e1, e2, e3, e4, e5, e6, e7, e8, e9, e10, e11, e12, e13, e14, e15, e16, e17, e18, e19, e20, e21, e22, e23, e24, e25, e26, e27, e28, e29, e30, e31, e32, e33, Gen0.bool_ne_zero, Bool.false_eq_true,
      ite_false, ne_eq, not_true_eq_false, not_false_eq_true]; sx_step)
    sx_step
    rfl

end Gen0.T20N

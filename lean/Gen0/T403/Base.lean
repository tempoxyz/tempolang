/-
  The tip403_registry op proofs' common steps, instantiated from Gen0/T20N/Base.lean:
  ws() (the @once fill of the constants), the frame Ag, the outcome relation
  Matches with gen0's error numbers for tip403_registry, and the side-condition tactics.
-/
import Gen0.T20N.Base
import Gen0.T403.Host

set_option linter.unusedSimpArgs false

namespace Gen0.T403
open Tl0
open Gen0.T20N (sx_gassign W_write4_far W_write64_far read64_write4_far)

theorem wb_add_toNat {E : Env} (M : Mod E) (k : Nat) (hk : k ≤ 1216) :
    (BitVec.ofNat 64 M.wbI.addr + BitVec.ofNat 64 k).toNat = M.wbI.addr + k := by
  have := M.data
  simp only [InData] at this
  rw [toNat_add_lit _ _ (by rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega)]; omega), BitVec.toNat_ofNat,
    Nat.mod_eq_of_lt (by omega)]

theorem wb_add_data {E : Env} (M : Mod E) (k : Nat) (hk : k + 32 ≤ 1216) :
    InData E (BitVec.ofNat 64 M.wbI.addr + BitVec.ofNat 64 k).toNat 32 := by
  have := M.data
  simp only [InData] at *
  rw [wb_add_toNat M k (by omega)]; omega

/-- ws(): the workspace's address; afterwards the constants are there and the flag is set, and no
byte outside the constants and the flag changed. -/
theorem ws_spec {E : Env} (M : Mod E) (s : State) (hI : Init M s.mem) (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "tlg_tip403_registry_ws" []) s (fun o τ => o = .ok M.w ∧ ∃ m, τ = { s with mem := m } ∧
      Consts m M.wb ∧ m.read64 M.fl ≠ 0 ∧
      ∀ x, (x < M.wb + 544 ∨ M.wb + 1056 ≤ x) → (x < M.fl ∨ M.fl + 8 ≤ x) → m x = s.mem x) := by
  have hwd := M.data
  have hfd := M.dataF
  have hdj := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call M.ws rfl (by omega)
  simp only [g0_tlg_tip403_registry_ws]
  apply sx_ite'
  simp only [pe, lookupLocal, State.enter, List.zip_nil_left, List.reverse_nil, M.globF, M.tyF, binop_eq']
  sx_red
  by_cases hf : s.mem.read64 M.flI.addr = 0
  case neg =>
    have hb : (s.mem.read64 M.flI.addr == 0#64) = false := by simpa using hf
    simp only [hb, Tl0.bool, ite_false, not_true_eq_false, Bool.false_eq_true]
    apply sx_nil; sx_red
    apply sx_ret'
    simp only [pe, M.glob]
    sx_red
    exact ⟨rfl, s.mem, rfl, hI hf, hf, fun _ _ _ => rfl⟩
  have hb : (s.mem.read64 M.flI.addr == 0#64) = true := by simpa using hf
  simp only [hb, Tl0.bool, ite_true, show ¬ (1 : Word) = 0 by decide, not_false_eq_true]
  refine sx_gassign rfl rfl M.globF M.tyF ?_
  iterate 16
    apply sx_expr_call'
    simp only [pes, pe, M.glob]
    sx_red
    refine (lr_set_spec M.set _ _ _ _ _ _ (wb_add_data M _ (by decide)) (by dsimp only; omega)).mono ?_
    rintro o τ ⟨rfl, rfl⟩
    simp only [Post.bind_ok']
  apply sx_nil; sx_red
  apply sx_ret'
  simp only [pe, M.glob]
  sx_red
  have hwN : (BitVec.ofNat 64 M.wbI.addr).toNat = M.wbI.addr := M.w_toNat
  simp only [hwN]
  refine ⟨rfl, _, rfl, ?_, ?_, ?_⟩
  · intro c hc
    simp only [Mod.wb]
    rcases (by omega : c = 0 ∨ c = 1 ∨ c = 2 ∨ c = 3 ∨ c = 4 ∨ c = 5 ∨ c = 6 ∨ c = 7 ∨ c = 8 ∨ c = 9 ∨ c = 10 ∨ c = 11 ∨ c = 12 ∨ c = 13 ∨ c = 14 ∨ c = 15) with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    simp (disch := omega) only [Nat.reduceMul, Nat.add_assoc, Nat.reduceAdd, W_write4_far, write4_W] <;> rfl
  · simp only [Mod.fl]
    simp (disch := omega) only [read64_write4_far, Mem.read64_write64_same]
    decide
  · intro x h1 h2
    simp only [Mod.wb, Mod.fl] at h1 h2
    simp (disch := omega) only [write4_far, Mem.write64_far]

/-- The module's op functions and dispatcher in E. -/
structure Fns (E : Env) where
  create_policy : E.fn? "tlg_tip403_registry_create_policy" = some g0_tlg_tip403_registry_create_policy
  create_policy_with_accounts : E.fn? "tlg_tip403_registry_create_policy_with_accounts" = some g0_tlg_tip403_registry_create_policy_with_accounts
  create_compound_policy : E.fn? "tlg_tip403_registry_create_compound_policy" = some g0_tlg_tip403_registry_create_compound_policy
  set_policy_admin : E.fn? "tlg_tip403_registry_set_policy_admin" = some g0_tlg_tip403_registry_set_policy_admin
  modify_policy_whitelist : E.fn? "tlg_tip403_registry_modify_policy_whitelist" = some g0_tlg_tip403_registry_modify_policy_whitelist
  modify_policy_blacklist : E.fn? "tlg_tip403_registry_modify_policy_blacklist" = some g0_tlg_tip403_registry_modify_policy_blacklist
  set_receive_policy : E.fn? "tlg_tip403_registry_set_receive_policy" = some g0_tlg_tip403_registry_set_receive_policy
  receive_policy : E.fn? "tlg_tip403_registry_receive_policy" = some g0_tlg_tip403_registry_receive_policy
  check_receive_policy : E.fn? "tlg_tip403_registry_check_receive_policy" = some g0_tlg_tip403_registry_check_receive_policy
  migrate_transfer_policy_ids : E.fn? "tlg_tip403_registry_migrate_transfer_policy_ids" = some g0_tlg_tip403_registry_migrate_transfer_policy_ids
  migrate_transfer_policy_id : E.fn? "tlg_tip403_registry_migrate_transfer_policy_id" = some g0_tlg_tip403_registry_migrate_transfer_policy_id
  set_token_transfer_policy : E.fn? "tlg_tip403_registry_set_token_transfer_policy" = some g0_tlg_tip403_registry_set_token_transfer_policy
  token_policy_id : E.fn? "tlg_tip403_registry_token_policy_id" = some g0_tlg_tip403_registry_token_policy_id
  token_transfer_policy_id : E.fn? "tlg_tip403_registry_token_transfer_policy_id" = some g0_tlg_tip403_registry_token_transfer_policy_id
  is_authorized_as : E.fn? "tlg_tip403_registry_is_authorized_as" = some g0_tlg_tip403_registry_is_authorized_as
  get_policy_id_counter : E.fn? "tlg_tip403_registry_get_policy_id_counter" = some g0_tlg_tip403_registry_get_policy_id_counter
  policy_exists : E.fn? "tlg_tip403_registry_policy_exists" = some g0_tlg_tip403_registry_policy_exists
  policy_data : E.fn? "tlg_tip403_registry_policy_data" = some g0_tlg_tip403_registry_policy_data
  compound_policy_data : E.fn? "tlg_tip403_registry_compound_policy_data" = some g0_tlg_tip403_registry_compound_policy_data
  call : E.fn? "tlg_tip403_registry_call" = some g0_tlg_tip403_registry_call

/-! Agreement with the memory after ws() on the owned bytes outside gen0's let-locals and scratch. -/

def Ag (O : Nat → Prop) (wb : Nat) (m0 m : Mem) : Prop := ∀ x, O x → ¬ Scr wb x → m x = m0 x

theorem Ag.refl (O : Nat → Prop) (wb : Nat) (m0 : Mem) : Ag O wb m0 m0 := fun _ _ _ => rfl

/-- A step that writes one let-local or scratch word d. -/
theorem Ag.word {O : Nat → Prop} {wb d : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m)
    (hF : ∀ x, O x → (x < d ∨ d + 32 ≤ x) → m' x = m x)
    (hd : (wb + 32 ≤ d ∧ d + 32 ≤ wb + 544) ∨ (wb + 1056 ≤ d ∧ d + 32 ≤ wb + 1216)) :
    Ag O wb m0 m' := fun x hO hS => by
  rw [hF x hO (by simp only [Scr] at hS; omega)]; exact hA x hO hS

/-- A step that keeps every owned byte. -/
theorem Ag.keep {O : Nat → Prop} {wb : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m) (hF : ∀ x, O x → m' x = m x) :
    Ag O wb m0 m' := fun x hO hS => by rw [hF x hO]; exact hA x hO hS

/-- An owned word outside the let-locals and scratch reads as after ws(). -/
theorem Ag.W {O : Nat → Prop} {wb p : Nat} {m0 m : Mem} (hA : Ag O wb m0 m)
    (hp : ∀ x, p ≤ x → x < p + 32 → O x ∧ ¬ Scr wb x) : W m p = W m0 p :=
  W_congr fun x h1 h2 => hA x (hp x h1 h2).1 (hp x h1 h2).2

/-- The value an op returns for a revert, as gen0 numbers tip403_registry's errors. -/
def errCode : String → Option Word
  | "IncompatiblePolicyType" => some 1
  | "UnderOverflow" => some 2
  | "VirtualAddressNotAllowed" => some 3
  | "PolicyNotFound" => some 4
  | "PolicyNotSimple" => some 5
  | "Unauthorized" => some 6
  | "InvalidPolicyType" => some 7
  | "InvalidRecoveryAuthority" => some 8
  | "InvalidReceivePolicyType" => some 9
  | "InvalidToken" => some 10
  | _ => none

/-- The op's return value and memory match the ledger's outcome r from S (as for tip20_core). -/
def Matches {E : Env} {O : Nat → Prop} (H : Host E O) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store)
    (ret : Word) (m : Mem) : Prop :=
  match r with
  | (.ok, S') => ret = 0 ∧ H.Rel m S'
  | (.stop (.revert n), _) => errCode n = some ret ∧ H.Rel m S
  | (.stop .overflow, _) => ret = Gen0.LR_FAULT
  | (.stop .underflow, _) => ret = Gen0.LR_FAULT
  | (.stop .divzero, _) => False

/-- The call returns normally, changes only memory and the carry, and matches r. -/
def OpPost {E : Env} {O : Nat → Prop} (H : Host E O) (σ : State) (S : Ledger.Store) (r : Ledger.Outcome × Ledger.Store) :
    Post Word := fun o τ => ∃ ret m c, o = .ok ret ∧ τ = { σ with mem := m, carry := c } ∧ Matches H S r ret m

theorem u128_tip403_registry (st : Nat) : Ledger.Specs.tip403_registry.u128 st = false := by
  unfold Ledger.Spec.u128
  have h : ∀ d ∈ Ledger.Specs.tip403_registry.states, d.u128 = false := by decide
  split
  · rename_i d hd; exact h d (List.mem_of_getElem? hd)
  · rfl

/-- Discharge a side condition: an address in range, a word owned or a depth bound. -/
syntax "t4_side" : tactic
macro_rules
  | `(tactic| t4_side) => `(tactic| first
    | (dsimp only; omega)
    | (intro x hx1 hx2
       simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, Own, Scr] at hx1 hx2 ⊢
       omega)
    | (simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, InData]
       omega))

/-- An owned word outside the let-locals and scratch. -/
syntax "t4_ag" : tactic
macro_rules
  | `(tactic| t4_ag) => `(tactic| (intro x hx1 hx2; simp only [Own, Scr]; omega))

/-- Close a case: the ledger's run of the op, unfolded, against the code's result. -/
syntax "t4_close" : tactic
macro_rules
  | `(tactic| t4_close) => `(tactic| simp [Matches, errCode, Ledger.runOp, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_tip403_registry, Ledger.W256, Gen0.argv, bind, Except.bind, *])

end Gen0.T403

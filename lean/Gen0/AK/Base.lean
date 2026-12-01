/-
  The account_keychain op proofs' common steps, instantiated from Gen0/T20N/Base.lean:
  ws() (the @once fill of the constants), the frame Ag, the outcome relation
  Matches with gen0's error numbers for account_keychain, and the side-condition tactics.
-/
import Gen0.T20N.Base
import Gen0.AK.Host

set_option linter.unusedSimpArgs false

namespace Gen0.AK
open Tl0
open Gen0.T20N (sx_gassign W_write4_far W_write64_far read64_write4_far)

theorem wb_add_toNat {E : Env} (M : Mod E) (k : Nat) (hk : k ≤ 1344) :
    (BitVec.ofNat 64 M.wbI.addr + BitVec.ofNat 64 k).toNat = M.wbI.addr + k := by
  have := M.data
  simp only [InData] at this
  rw [toNat_add_lit _ _ (by rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega)]; omega), BitVec.toNat_ofNat,
    Nat.mod_eq_of_lt (by omega)]

theorem wb_add_data {E : Env} (M : Mod E) (k : Nat) (hk : k + 32 ≤ 1344) :
    InData E (BitVec.ofNat 64 M.wbI.addr + BitVec.ofNat 64 k).toNat 32 := by
  have := M.data
  simp only [InData] at *
  rw [wb_add_toNat M k (by omega)]; omega

/-- ws(): the workspace's address; afterwards the constants are there and the flag is set, and no
byte outside the constants and the flag changed. -/
theorem ws_spec {E : Env} (M : Mod E) (s : State) (hI : Init M s.mem) (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "tlg_account_keychain_ws" []) s (fun o τ => o = .ok M.w ∧ ∃ m, τ = { s with mem := m } ∧
      Consts m M.wb ∧ m.read64 M.fl ≠ 0 ∧
      ∀ x, (x < M.wb + 544 ∨ M.wb + 640 ≤ x) → (x < M.fl ∨ M.fl + 8 ≤ x) → m x = s.mem x) := by
  have hwd := M.data
  have hfd := M.dataF
  have hdj := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call M.ws rfl (by omega)
  simp only [g0_tlg_account_keychain_ws]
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
  iterate 3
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
    rcases (by omega : c = 0 ∨ c = 1 ∨ c = 2) with rfl | rfl | rfl <;>
    simp (disch := omega) only [Nat.reduceMul, Nat.add_assoc, Nat.reduceAdd, W_write4_far, write4_W] <;> rfl
  · simp only [Mod.fl]
    simp (disch := omega) only [read64_write4_far, Mem.read64_write64_same]
    decide
  · intro x h1 h2
    simp only [Mod.wb, Mod.fl] at h1 h2
    simp (disch := omega) only [write4_far, Mem.write64_far]

/-- The module's op functions and dispatcher in E. -/
structure Fns (E : Env) where
  authorize_key : E.fn? "tlg_account_keychain_authorize_key" = some g0_tlg_account_keychain_authorize_key
  authorize_key_with_witness : E.fn? "tlg_account_keychain_authorize_key_with_witness" = some g0_tlg_account_keychain_authorize_key_with_witness
  get_transaction_key : E.fn? "tlg_account_keychain_get_transaction_key" = some g0_tlg_account_keychain_get_transaction_key
  is_admin_key : E.fn? "tlg_account_keychain_is_admin_key" = some g0_tlg_account_keychain_is_admin_key
  is_key_authorization_witness_burned : E.fn? "tlg_account_keychain_is_key_authorization_witness_burned" = some g0_tlg_account_keychain_is_key_authorization_witness_burned
  set_transaction_key : E.fn? "tlg_account_keychain_set_transaction_key" = some g0_tlg_account_keychain_set_transaction_key
  set_tx_origin : E.fn? "tlg_account_keychain_set_tx_origin" = some g0_tlg_account_keychain_set_tx_origin
  apply_limit : E.fn? "tlg_account_keychain_apply_limit" = some g0_tlg_account_keychain_apply_limit
  burn_key_authorization_witness : E.fn? "tlg_account_keychain_burn_key_authorization_witness" = some g0_tlg_account_keychain_burn_key_authorization_witness
  revoke_key : E.fn? "tlg_account_keychain_revoke_key" = some g0_tlg_account_keychain_revoke_key
  update_spending_limit : E.fn? "tlg_account_keychain_update_spending_limit" = some g0_tlg_account_keychain_update_spending_limit
  set_allowed_calls : E.fn? "tlg_account_keychain_set_allowed_calls" = some g0_tlg_account_keychain_set_allowed_calls
  remove_allowed_calls : E.fn? "tlg_account_keychain_remove_allowed_calls" = some g0_tlg_account_keychain_remove_allowed_calls
  authorize_transfer : E.fn? "tlg_account_keychain_authorize_transfer" = some g0_tlg_account_keychain_authorize_transfer
  authorize_approve : E.fn? "tlg_account_keychain_authorize_approve" = some g0_tlg_account_keychain_authorize_approve
  refund_spending_limit : E.fn? "tlg_account_keychain_refund_spending_limit" = some g0_tlg_account_keychain_refund_spending_limit
  get_key : E.fn? "tlg_account_keychain_get_key" = some g0_tlg_account_keychain_get_key
  get_remaining_limit : E.fn? "tlg_account_keychain_get_remaining_limit" = some g0_tlg_account_keychain_get_remaining_limit
  call : E.fn? "tlg_account_keychain_call" = some g0_tlg_account_keychain_call

/-! Agreement with the memory after ws() on the owned bytes outside gen0's let-locals and scratch. -/

def Ag (O : Nat → Prop) (wb : Nat) (m0 m : Mem) : Prop := ∀ x, O x → ¬ Scr wb x → m x = m0 x

theorem Ag.refl (O : Nat → Prop) (wb : Nat) (m0 : Mem) : Ag O wb m0 m0 := fun _ _ _ => rfl

/-- A step that writes one let-local or scratch word d. -/
theorem Ag.word {O : Nat → Prop} {wb d : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m)
    (hF : ∀ x, O x → (x < d ∨ d + 32 ≤ x) → m' x = m x)
    (hd : (wb + 32 ≤ d ∧ d + 32 ≤ wb + 544) ∨ (wb + 1056 ≤ d ∧ d + 32 ≤ wb + 1344)) :
    Ag O wb m0 m' := fun x hO hS => by
  rw [hF x hO (by simp only [Scr] at hS; omega)]; exact hA x hO hS

/-- A step that keeps every owned byte. -/
theorem Ag.keep {O : Nat → Prop} {wb : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m) (hF : ∀ x, O x → m' x = m x) :
    Ag O wb m0 m' := fun x hO hS => by rw [hF x hO]; exact hA x hO hS

/-- An owned word outside the let-locals and scratch reads as after ws(). -/
theorem Ag.W {O : Nat → Prop} {wb p : Nat} {m0 m : Mem} (hA : Ag O wb m0 m)
    (hp : ∀ x, p ≤ x → x < p + 32 → O x ∧ ¬ Scr wb x) : W m p = W m0 p :=
  W_congr fun x h1 h2 => hA x (hp x h1 h2).1 (hp x h1 h2).2

/-- The value an op returns for a revert, as gen0 numbers account_keychain's errors. -/
def errCode : String → Option Word
  | "UnauthorizedCaller" => some 1
  | "InvalidKeyId" => some 2
  | "ZeroPublicKey" => some 3
  | "ExpiryInPast" => some 4
  | "KeyAlreadyExists" => some 5
  | "KeyAlreadyRevoked" => some 6
  | "InvalidSignatureType" => some 7
  | "InvalidSpendingLimit" => some 8
  | "InvalidCallScope" => some 9
  | "KeyAuthorizationWitnessAlreadyBurned" => some 10
  | "KeyNotFound" => some 11
  | "KeyExpired" => some 12
  | "WitnessMismatch" => some 13
  | "SpendingLimitExceeded" => some 14
  | "Unreachable" => some 15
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

theorem u128_account_keychain (st : Nat) : Ledger.Specs.account_keychain.u128 st = false := by
  unfold Ledger.Spec.u128
  have h : ∀ d ∈ Ledger.Specs.account_keychain.states, d.u128 = false := by decide
  split
  · rename_i d hd; exact h d (List.mem_of_getElem? hd)
  · rfl

/-- Discharge a side condition: an address in range, a word owned or a depth bound. -/
syntax "ak_side" : tactic
macro_rules
  | `(tactic| ak_side) => `(tactic| first
    | (dsimp only; omega)
    | (intro x hx1 hx2
       simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, Own, Scr] at hx1 hx2 ⊢
       omega)
    | (simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, InData]
       omega))

/-- An owned word outside the let-locals and scratch. -/
syntax "ak_ag" : tactic
macro_rules
  | `(tactic| ak_ag) => `(tactic| (intro x hx1 hx2; simp only [Own, Scr]; omega))

/-- Close a case: the ledger's run of the op, unfolded, against the code's result. -/
syntax "ak_close" : tactic
macro_rules
  | `(tactic| ak_close) => `(tactic| simp [Matches, errCode, Ledger.runOp, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_account_keychain, Ledger.W256, Gen0.argv, bind, Except.bind, *])

end Gen0.AK

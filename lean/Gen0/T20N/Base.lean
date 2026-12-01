/-
  The tip20_node op proofs' common steps: the global scalar assignment rule,
  ws() (the @once fill of the constants), the frame Ag over the bytes the op
  owns outside gen0's let-locals and scratch, the outcome relation Matches
  with gen0's error numbers for tip20_node, and the side-condition tactics.
-/
import Gen0.T20N.Host

set_option linter.unusedSimpArgs false

namespace Gen0.T20N
open Tl0

section rules
variable {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow}

/-- x = e for a global u64 scalar x. -/
theorem sx_gassign {x : String} {e : Expr} {v : Word} {σ1 : State} {gi : GInfo}
    (he : pe E e σ = some (v, σ1)) (hl : setLocal σ1.locals x v = none) (hg : E.glob? x = some gi)
    (hty : gi.ty = .scalar .u64)
    (h : Wp E (.stmts rest) { σ1 with mem := σ1.mem.write64 gi.addr v } Q) :
    Wp E (.stmts (.assign x e :: rest)) σ Q := by
  obtain ⟨ga, gt⟩ := gi
  simp only at hty
  subst hty
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe he]
  simp only [Post.bind, WpT.done_iff, hl, hg, Post.lift, Post.seq]
  exact h

end rules

theorem W_write4_far (m : Mem) (d p : Nat) (l0 l1 l2 l3 : Word) (h : p + 32 ≤ d ∨ d + 32 ≤ p) :
    W (write4 m d l0 l1 l2 l3) p = W m p :=
  W_congr fun x h1 h2 => write4_far _ _ _ _ _ _ x (by omega)

theorem W_write64_far (m : Mem) (a p : Nat) (v : Word) (h : p + 32 ≤ a ∨ a + 8 ≤ p) :
    W (m.write64 a v) p = W m p :=
  W_congr fun x h1 h2 => Mem.write64_far _ _ _ _ (by omega)

theorem read64_write4_far (m : Mem) (d p : Nat) (l0 l1 l2 l3 : Word) (h : p + 8 ≤ d ∨ d + 32 ≤ p) :
    (write4 m d l0 l1 l2 l3).read64 p = m.read64 p :=
  Mem.read64_congr fun i hi => write4_far _ _ _ _ _ _ _ (by omega)

theorem wb_add_toNat {E : Env} (M : Mod E) (k : Nat) (hk : k ≤ 1312) :
    (BitVec.ofNat 64 M.wbI.addr + BitVec.ofNat 64 k).toNat = M.wbI.addr + k := by
  have := M.data
  simp only [InData] at this
  rw [toNat_add_lit _ _ (by rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega)]; omega), BitVec.toNat_ofNat,
    Nat.mod_eq_of_lt (by omega)]

theorem wb_add_data {E : Env} (M : Mod E) (k : Nat) (hk : k + 32 ≤ 1312) :
    InData E (BitVec.ofNat 64 M.wbI.addr + BitVec.ofNat 64 k).toNat 32 := by
  have := M.data
  simp only [InData] at *
  rw [wb_add_toNat M k (by omega)]; omega

/-- ws(): the workspace's address; afterwards the constants are there and the flag is set, and no
byte outside the constants and the flag changed. -/
theorem ws_spec {E : Env} (M : Mod E) (s : State) (hI : Init M s.mem) (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "tlg_tip20_node_ws" []) s (fun o τ => o = .ok M.w ∧ ∃ m, τ = { s with mem := m } ∧
      Consts m M.wb ∧ m.read64 M.fl ≠ 0 ∧
      ∀ x, (x < M.wb + 544 ∨ M.wb + 928 ≤ x) → (x < M.fl ∨ M.fl + 8 ≤ x) → m x = s.mem x) := by
  have hwd := M.data
  have hfd := M.dataF
  have hdj := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call M.ws rfl (by omega)
  simp only [g0_tlg_tip20_node_ws]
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
  iterate 12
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
    rcases (by omega : c = 0 ∨ c = 1 ∨ c = 2 ∨ c = 3 ∨ c = 4 ∨ c = 5 ∨ c = 6 ∨ c = 7 ∨ c = 8 ∨ c = 9 ∨ c = 10 ∨
      c = 11) with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    simp (disch := omega) only [Nat.reduceMul, Nat.add_assoc, Nat.reduceAdd, W_write4_far, write4_W] <;> rfl
  · simp only [Mod.fl]
    simp (disch := omega) only [read64_write4_far, Mem.read64_write64_same]
    decide
  · intro x h1 h2
    simp only [Mod.wb, Mod.fl] at h1 h2
    simp (disch := omega) only [write4_far, Mem.write64_far]

/-- The module's op functions and dispatcher in E. -/
structure Fns (E : Env) where
  balance_of : E.fn? "tlg_tip20_node_balance_of" = some g0_tlg_tip20_node_balance_of
  allowance_of : E.fn? "tlg_tip20_node_allowance_of" = some g0_tlg_tip20_node_allowance_of
  get_total_supply : E.fn? "tlg_tip20_node_get_total_supply" = some g0_tlg_tip20_node_get_total_supply
  get_supply_cap : E.fn? "tlg_tip20_node_get_supply_cap" = some g0_tlg_tip20_node_get_supply_cap
  is_paused : E.fn? "tlg_tip20_node_is_paused" = some g0_tlg_tip20_node_is_paused
  decimals : E.fn? "tlg_tip20_node_decimals" = some g0_tlg_tip20_node_decimals
  quote_token : E.fn? "tlg_tip20_node_quote_token" = some g0_tlg_tip20_node_quote_token
  next_quote_token : E.fn? "tlg_tip20_node_next_quote_token" = some g0_tlg_tip20_node_next_quote_token
  nonces : E.fn? "tlg_tip20_node_nonces" = some g0_tlg_tip20_node_nonces
  has_role : E.fn? "tlg_tip20_node_has_role" = some g0_tlg_tip20_node_has_role
  get_role_admin : E.fn? "tlg_tip20_node_get_role_admin" = some g0_tlg_tip20_node_get_role_admin
  pause_role : E.fn? "tlg_tip20_node_pause_role" = some g0_tlg_tip20_node_pause_role
  unpause_role : E.fn? "tlg_tip20_node_unpause_role" = some g0_tlg_tip20_node_unpause_role
  issuer_role : E.fn? "tlg_tip20_node_issuer_role" = some g0_tlg_tip20_node_issuer_role
  burn_blocked_role : E.fn? "tlg_tip20_node_burn_blocked_role" = some g0_tlg_tip20_node_burn_blocked_role
  burn_at_role : E.fn? "tlg_tip20_node_burn_at_role" = some g0_tlg_tip20_node_burn_at_role
  get_global_reward_per_token : E.fn? "tlg_tip20_node_get_global_reward_per_token" = some g0_tlg_tip20_node_get_global_reward_per_token
  get_opted_in_supply : E.fn? "tlg_tip20_node_get_opted_in_supply" = some g0_tlg_tip20_node_get_opted_in_supply
  user_reward_info : E.fn? "tlg_tip20_node_user_reward_info" = some g0_tlg_tip20_node_user_reward_info
  get_pending_rewards : E.fn? "tlg_tip20_node_get_pending_rewards" = some g0_tlg_tip20_node_get_pending_rewards
  approve : E.fn? "tlg_tip20_node_approve" = some g0_tlg_tip20_node_approve
  transfer_policy_id : E.fn? "tlg_tip20_node_transfer_policy_id" = some g0_tlg_tip20_node_transfer_policy_id
  transfer : E.fn? "tlg_tip20_node_transfer" = some g0_tlg_tip20_node_transfer
  mint : E.fn? "tlg_tip20_node_mint" = some g0_tlg_tip20_node_mint
  burn : E.fn? "tlg_tip20_node_burn" = some g0_tlg_tip20_node_burn
  burn_from : E.fn? "tlg_tip20_node_burn_from" = some g0_tlg_tip20_node_burn_from
  set_role : E.fn? "tlg_tip20_node_set_role" = some g0_tlg_tip20_node_set_role
  renounce_role : E.fn? "tlg_tip20_node_renounce_role" = some g0_tlg_tip20_node_renounce_role
  set_role_admin : E.fn? "tlg_tip20_node_set_role_admin" = some g0_tlg_tip20_node_set_role_admin
  pause : E.fn? "tlg_tip20_node_pause" = some g0_tlg_tip20_node_pause
  unpause : E.fn? "tlg_tip20_node_unpause" = some g0_tlg_tip20_node_unpause
  set_supply_cap : E.fn? "tlg_tip20_node_set_supply_cap" = some g0_tlg_tip20_node_set_supply_cap
  change_policy : E.fn? "tlg_tip20_node_change_policy" = some g0_tlg_tip20_node_change_policy
  set_next_quote : E.fn? "tlg_tip20_node_set_next_quote" = some g0_tlg_tip20_node_set_next_quote
  call : E.fn? "tlg_tip20_node_call" = some g0_tlg_tip20_node_call

/-! Agreement with the memory after ws() on the owned bytes outside gen0's let-locals and scratch. -/

def Ag (O : Nat → Prop) (wb : Nat) (m0 m : Mem) : Prop := ∀ x, O x → ¬ Scr wb x → m x = m0 x

theorem Ag.refl (O : Nat → Prop) (wb : Nat) (m0 : Mem) : Ag O wb m0 m0 := fun _ _ _ => rfl

/-- A step that writes one let-local or scratch word d. -/
theorem Ag.word {O : Nat → Prop} {wb d : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m)
    (hF : ∀ x, O x → (x < d ∨ d + 32 ≤ x) → m' x = m x)
    (hd : (wb + 32 ≤ d ∧ d + 32 ≤ wb + 544) ∨ (wb + 1056 ≤ d ∧ d + 32 ≤ wb + 1312)) :
    Ag O wb m0 m' := fun x hO hS => by
  rw [hF x hO (by simp only [Scr] at hS; omega)]; exact hA x hO hS

/-- A step that keeps every owned byte. -/
theorem Ag.keep {O : Nat → Prop} {wb : Nat} {m0 m m' : Mem} (hA : Ag O wb m0 m) (hF : ∀ x, O x → m' x = m x) :
    Ag O wb m0 m' := fun x hO hS => by rw [hF x hO]; exact hA x hO hS

/-- An owned word outside the let-locals and scratch reads as after ws(). -/
theorem Ag.W {O : Nat → Prop} {wb p : Nat} {m0 m : Mem} (hA : Ag O wb m0 m)
    (hp : ∀ x, p ≤ x → x < p + 32 → O x ∧ ¬ Scr wb x) : W m p = W m0 p :=
  W_congr fun x h1 h2 => hA x (hp x h1 h2).1 (hp x h1 h2).2

/-- The value an op returns for a revert, as gen0 numbers tip20_node's errors. -/
def errCode : String → Option Word
  | "UnderOverflow" => some 1
  | "Paused" => some 2
  | "Unauthorized" => some 3
  | "InvalidSupplyCap" => some 4
  | "SupplyCapExceeded" => some 5
  | "InvalidPolicy" => some 6
  | "InvalidQuote" => some 7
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

theorem u128_tip20_node (st : Nat) : Ledger.Specs.tip20_node.u128 st = false := by
  unfold Ledger.Spec.u128
  have h : ∀ d ∈ Ledger.Specs.tip20_node.states, d.u128 = false := by decide
  split
  · rename_i d hd; exact h d (List.mem_of_getElem? hd)
  · rfl

/-- Discharge a side condition: an address in range, a word owned or a depth bound. -/
syntax "n0_side" : tactic
macro_rules
  | `(tactic| n0_side) => `(tactic| first
    | (dsimp only; omega)
    | (intro x hx1 hx2
       simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, Own, Scr] at hx1 hx2 ⊢
       omega)
    | (simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, InData]
       omega))

/-- An owned word outside the let-locals and scratch. -/
syntax "n0_ag" : tactic
macro_rules
  | `(tactic| n0_ag) => `(tactic| (intro x hx1 hx2; simp only [Own, Scr]; omega))

/-- Close a case: the ledger's run of the op, unfolded, against the code's result. -/
syntax "n0_close" : tactic
macro_rules
  | `(tactic| n0_close) => `(tactic| simp [Matches, errCode, Ledger.runOp, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_tip20_node, Ledger.W256, Gen0.argv, bind, Except.bind, *])

end Gen0.T20N

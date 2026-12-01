/-
  The stablecoin_dex_node op proofs' common steps, instantiated from Gen0/T20N/Base.lean:
  ws() (the @once fill of the constants), the frame Ag, the outcome relation
  Matches with gen0's error numbers for stablecoin_dex_node, and the side-condition tactics.
-/
import Gen0.T20N.Base
import Gen0.DEX.Host

set_option linter.unusedSimpArgs false

namespace Gen0.DEX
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
    Wp E (.call "tlg_stablecoin_dex_node_ws" []) s (fun o τ => o = .ok M.w ∧ ∃ m, τ = { s with mem := m } ∧
      Consts m M.wb ∧ m.read64 M.fl ≠ 0 ∧
      ∀ x, (x < M.wb + 544 ∨ M.wb + 864 ≤ x) → (x < M.fl ∨ M.fl + 8 ≤ x) → m x = s.mem x) := by
  have hwd := M.data
  have hfd := M.dataF
  have hdj := M.disjF
  obtain ⟨hw1, hw2, hw3⟩ := hwd
  obtain ⟨hf1, hf2, hf3⟩ := hfd
  apply sx_call M.ws rfl (by omega)
  simp only [g0_tlg_stablecoin_dex_node_ws]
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
  iterate 10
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
    rcases (by omega : c = 0 ∨ c = 1 ∨ c = 2 ∨ c = 3 ∨ c = 4 ∨ c = 5 ∨ c = 6 ∨ c = 7 ∨ c = 8 ∨ c = 9) with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    simp (disch := omega) only [Nat.reduceMul, Nat.add_assoc, Nat.reduceAdd, W_write4_far, write4_W] <;> rfl
  · simp only [Mod.fl]
    simp (disch := omega) only [read64_write4_far, Mem.read64_write64_same]
    decide
  · intro x h1 h2
    simp only [Mod.wb, Mod.fl] at h1 h2
    simp (disch := omega) only [write4_far, Mem.write64_far]

/-- The module's op functions and dispatcher in E. -/
structure Fns (E : Env) where
  min_tick : E.fn? "tlg_stablecoin_dex_node_min_tick" = some g0_tlg_stablecoin_dex_node_min_tick
  max_tick : E.fn? "tlg_stablecoin_dex_node_max_tick" = some g0_tlg_stablecoin_dex_node_max_tick
  tick_spacing : E.fn? "tlg_stablecoin_dex_node_tick_spacing" = some g0_tlg_stablecoin_dex_node_tick_spacing
  price_scale : E.fn? "tlg_stablecoin_dex_node_price_scale" = some g0_tlg_stablecoin_dex_node_price_scale
  min_order_amount : E.fn? "tlg_stablecoin_dex_node_min_order_amount" = some g0_tlg_stablecoin_dex_node_min_order_amount
  min_price : E.fn? "tlg_stablecoin_dex_node_min_price" = some g0_tlg_stablecoin_dex_node_min_price
  max_price : E.fn? "tlg_stablecoin_dex_node_max_price" = some g0_tlg_stablecoin_dex_node_max_price
  get_next_order_id : E.fn? "tlg_stablecoin_dex_node_get_next_order_id" = some g0_tlg_stablecoin_dex_node_get_next_order_id
  balance_of : E.fn? "tlg_stablecoin_dex_node_balance_of" = some g0_tlg_stablecoin_dex_node_balance_of
  book_index_for_key : E.fn? "tlg_stablecoin_dex_node_book_index_for_key" = some g0_tlg_stablecoin_dex_node_book_index_for_key
  book_key_for_index : E.fn? "tlg_stablecoin_dex_node_book_key_for_index" = some g0_tlg_stablecoin_dex_node_book_key_for_index
  pair_key : E.fn? "tlg_stablecoin_dex_node_pair_key" = some g0_tlg_stablecoin_dex_node_pair_key
  create_pair : E.fn? "tlg_stablecoin_dex_node_create_pair" = some g0_tlg_stablecoin_dex_node_create_pair
  set_book_index : E.fn? "tlg_stablecoin_dex_node_set_book_index" = some g0_tlg_stablecoin_dex_node_set_book_index
  books : E.fn? "tlg_stablecoin_dex_node_books" = some g0_tlg_stablecoin_dex_node_books
  tick_to_price : E.fn? "tlg_stablecoin_dex_node_tick_to_price" = some g0_tlg_stablecoin_dex_node_tick_to_price
  price_to_tick : E.fn? "tlg_stablecoin_dex_node_price_to_tick" = some g0_tlg_stablecoin_dex_node_price_to_tick
  storage_credits_of : E.fn? "tlg_stablecoin_dex_node_storage_credits_of" = some g0_tlg_stablecoin_dex_node_storage_credits_of
  get_order : E.fn? "tlg_stablecoin_dex_node_get_order" = some g0_tlg_stablecoin_dex_node_get_order
  get_tick_level : E.fn? "tlg_stablecoin_dex_node_get_tick_level" = some g0_tlg_stablecoin_dex_node_get_tick_level
  withdraw : E.fn? "tlg_stablecoin_dex_node_withdraw" = some g0_tlg_stablecoin_dex_node_withdraw
  call : E.fn? "tlg_stablecoin_dex_node_call" = some g0_tlg_stablecoin_dex_node_call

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

/-- The value an op returns for a revert, as gen0 numbers stablecoin_dex_node's errors. -/
def errCode : String → Option Word
  | "PairDoesNotExist" => some 1
  | "PairAlreadyExists" => some 2
  | "VecFull" => some 3
  | "Unreachable" => some 4
  | "IndexAlreadySet" => some 5
  | "InvalidTick" => some 6
  | "TickOutOfBounds" => some 7
  | "UnknownOrderVersion" => some 8
  | "OrderDoesNotExist" => some 9
  | "UnderOverflow" => some 10
  | "InsufficientBalance" => some 11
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

/-- The spec's u128 states: ol_rem, ol_next, ov_rem, ov_next, the levels' heads, tails and
liquidity, lv_first, lv_next, lv_total. A write past 2^128 - 1 into one is an overflow. -/
def U128St (st : Nat) : Prop := st = 14 ∨ st = 16 ∨ st = 25 ∨ st = 27 ∨ (30 ≤ st ∧ st ≤ 40)

instance : DecidablePred U128St := fun st => by unfold U128St; infer_instance

theorem u128_stablecoin_dex_node (st : Nat) : Ledger.Specs.stablecoin_dex_node.u128 st = decide (U128St st) := by
  have h1 : ∀ n, n < 64 → Ledger.Specs.stablecoin_dex_node.u128 n = decide (U128St n) := by decide
  by_cases h : st < 64
  · exact h1 st h
  · have hl : Ledger.Specs.stablecoin_dex_node.states.length ≤ st := by
      simp only [Ledger.Specs.stablecoin_dex_node, List.length_cons, List.length_nil]
      omega
    have hn : Ledger.Specs.stablecoin_dex_node.u128 st = false := by
      simp only [Ledger.Spec.u128, List.getElem?_eq_none hl]
    rw [hn, eq_comm, decide_eq_false_iff_not]
    simp only [U128St]
    omega

/-- Discharge a side condition: an address in range, a word owned or a depth bound. -/
syntax "dx_side" : tactic
macro_rules
  | `(tactic| dx_side) => `(tactic| first
    | (dsimp only; omega)
    | (intro x hx1 hx2
       simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, Own, Scr] at hx1 hx2 ⊢
       omega)
    | (simp (disch := sx_arith) only [toNat_add_lit, BitVec.reduceToNat, InData]
       omega))

/-- An owned word outside the let-locals and scratch. -/
syntax "dx_ag" : tactic
macro_rules
  | `(tactic| dx_ag) => `(tactic| (intro x hx1 hx2; simp only [Own, Scr]; omega))

/-- Close a case: the ledger's run of the op, unfolded, against the code's result. -/
syntax "dx_close" : tactic
macro_rules
  | `(tactic| dx_close) => `(tactic| simp [Matches, errCode, Ledger.runOp, Ledger.execB, Ledger.execS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.assignStep, Ledger.AOp.apply, Ledger.Cmp.holds,
      Ledger.upd, u128_stablecoin_dex_node, U128St, Ledger.W256, Gen0.argv, bind, Except.bind, *])

end Gen0.DEX

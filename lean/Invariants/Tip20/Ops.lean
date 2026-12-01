/-
  TIP-20's state transitions, op by op, for examples/tip20.tl (the parser
  bridge's AST Ledger.Specs.tip20, bound to the source by its sha256): for
  every argument and every state, exactly when each value-moving op
  completes and exactly the state it leaves (the state-delta half of
  TEMPO-TIP20-TRANSFER-EVENTS, and the allowance rules). An op that does
  not complete leaves the state as it was (step_of_stop). Cells are
  (state, key, key) with the layout of Invariants.Tip20.tip20_layout;
  Store.get_set reads a cell of a written store.

  The memo variants (transfer_with_memo, transfer_from_with_memo,
  mint_with_memo, burn_with_memo) run exactly as their plain ops on the
  same arguments: the memo is an argument no statement reads.
-/
import Invariants.Tip20.Authz

open Ledger Ledger.Specs

namespace Invariants.Tip20

theorem find_name_unique : ∀ (l : List Op) (n : String) (o : Op), (l.map (·.name)).Nodup → o ∈ l → o.name = n →
    l.find? (·.name == n) = some o
  | [], _, _, _, ho, _ => by cases ho
  | p :: t, n, o, hnd, ho, hn => by
    simp only [List.map_cons, List.nodup_cons, List.mem_map] at hnd
    by_cases hp : p.name = n
    · simp only [List.find?, hp, beq_self_eq_true]
      rcases List.mem_cons.mp ho with rfl | ho
      · rfl
      · exact absurd ⟨o, ho, hn.trans hp.symm⟩ hnd.1
    · have hb : (p.name == n) = false := by simp [hp]
      simp only [List.find?, hb]
      rcases List.mem_cons.mp ho with rfl | ho
      · exact absurd hn hp
      · exact find_name_unique t n o hnd.2 ho hn

theorem tip20_names_nodup : (tip20.ops.map (·.name)).Nodup := by decide +kernel

/-- The op of tip20.tl named n is the one op? finds. -/
theorem tip20_op {o : Op} {n : String} (ho : o ∈ tip20.ops) (hn : o.name = n) : tip20.op? n = some o :=
  find_name_unique tip20.ops n o tip20_names_nodup ho hn

def MAX_U256 : Nat := 115792089237316195423570985008687907853269984665640564039457584007913129639935
/-- The token's own address (TOKEN): the reward pool's balance. -/
def TOKEN : Nat := 0x20c0000000000000000000000000000000000001

theorem max_u256_eq : MAX_U256 + 1 = W256 := by decide

/-- Close what is left by splitting the semantics' remaining branches. -/
macro "tip20_fin" : tactic => `(tactic| repeat' (split <;> (try simp_all [Store.get_set, upd])))

macro "tip20_run" : tactic => `(tactic| simp only [runOp, step, execB, execS, evalCond, Ctx.eval, evalE,
  assignStep, AOp.apply, Cmp.holds, Spec.u128, bind, Except.bind, forLoop, upd])

/-- transfer(sender, to, amount): completes exactly when unpaused, to is a
valid, non-reserved recipient, TIP-403 lets sender send and to receive,
amount <= balance[sender], and the credit fits u256; then amount moves from
balance[sender] to balance[to] and nothing else changes. -/
theorem tip20_transfer : ∀ o ∈ tip20.ops, o.name = "transfer" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (4, 0, 0) = 0 ∧ s.get (16, args 1, 0) = 0 ∧ s.get (13, args 0, 0) = 1 ∧ s.get (14, args 1, 0) = 1 ∧
        s.get (17, args 1, 0) = 0 ∧ args 2 ≤ s.get (0, args 0, 0) ∧
        (s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2 < W256) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s =
          (s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).set (0, args 1, 0)
            ((s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[0] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero]
  tip20_run
  by_cases h1 : s.get (4, 0, 0) = 0 <;> simp [h1]
  by_cases h2 : s.get (16, args 1, 0) = 0 <;> simp [h2]
  by_cases h3 : s.get (13, args 0, 0) = 1 <;> simp [h3]
  by_cases h4 : s.get (14, args 1, 0) = 1 <;> simp [h4]
  by_cases h5 : s.get (17, args 1, 0) = 0 <;> simp [h5]
  by_cases h6 : args 2 ≤ s.get (0, args 0, 0) <;> simp [h6]
  by_cases h7 : (s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 2)).get (0, args 1, 0) + args 2 < W256 <;> simp [h7]

theorem tip20_transfer_with_memo : ∀ o ∈ tip20.ops, o.name = "transfer_with_memo" → ∀ o' ∈ tip20.ops,
    o'.name = "transfer" → ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      runOp tip20 o args arrs s = runOp tip20 o' args arrs s := by
  intro o ho hn o' ho' hn' args arrs s
  obtain rfl : o = tip20.ops[1] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  obtain rfl : o' = tip20.ops[0] := Option.some.inj ((tip20_op ho' hn').symm.trans rfl)
  rfl

theorem tip20_transfer_from_with_memo : ∀ o ∈ tip20.ops, o.name = "transfer_from_with_memo" → ∀ o' ∈ tip20.ops,
    o'.name = "transfer_from" → ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      runOp tip20 o args arrs s = runOp tip20 o' args arrs s := by
  intro o ho hn o' ho' hn' args arrs s
  obtain rfl : o = tip20.ops[3] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  obtain rfl : o' = tip20.ops[2] := Option.some.inj ((tip20_op ho' hn').symm.trans rfl)
  rfl

theorem tip20_mint_with_memo : ∀ o ∈ tip20.ops, o.name = "mint_with_memo" → ∀ o' ∈ tip20.ops,
    o'.name = "mint" → ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      runOp tip20 o args arrs s = runOp tip20 o' args arrs s := by
  intro o ho hn o' ho' hn' args arrs s
  obtain rfl : o = tip20.ops[7] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  obtain rfl : o' = tip20.ops[6] := Option.some.inj ((tip20_op ho' hn').symm.trans rfl)
  rfl

theorem tip20_burn_with_memo : ∀ o ∈ tip20.ops, o.name = "burn_with_memo" → ∀ o' ∈ tip20.ops,
    o'.name = "burn" → ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      runOp tip20 o args arrs s = runOp tip20 o' args arrs s := by
  intro o ho hn o' ho' hn' args arrs s
  obtain rfl : o = tip20.ops[9] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  obtain rfl : o' = tip20.ops[8] := Option.some.inj ((tip20_op ho' hn').symm.trans rfl)
  rfl

/-- transfer_from(sender, from, to, amount): completes exactly when
unpaused, to is a valid, non-reserved recipient, TIP-403 lets from send and
to receive, amount <= allowance[from][sender], amount <= balance[from], and
the credit fits u256. Then the allowance falls by amount unless it is
u256::MAX (an infinite allowance is not spent), amount moves from
balance[from] to balance[to], and nothing else changes. -/
theorem tip20_transfer_from : ∀ o ∈ tip20.ops, o.name = "transfer_from" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      let A := if s.get (1, args 1, args 0) = MAX_U256 then s
        else s.set (1, args 1, args 0) (s.get (1, args 1, args 0) - args 3)
      let B := A.set (0, args 1, 0) (s.get (0, args 1, 0) - args 3)
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (4, 0, 0) = 0 ∧ s.get (16, args 2, 0) = 0 ∧ s.get (13, args 1, 0) = 1 ∧ s.get (14, args 2, 0) = 1 ∧
        args 3 ≤ s.get (1, args 1, args 0) ∧ s.get (17, args 2, 0) = 0 ∧ args 3 ≤ s.get (0, args 1, 0) ∧
        B.get (0, args 2, 0) + args 3 < W256) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s = B.set (0, args 2, 0) (B.get (0, args 2, 0) + args 3)) := by
  intro o ho hn args arrs s
  delta MAX_U256
  obtain rfl : o = tip20.ops[2] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ]
  tip20_run
  by_cases h1 : s.get (4, 0, 0) = 0 <;> simp [h1]
  by_cases h2 : s.get (16, args 2, 0) = 0 <;> simp [h2]
  by_cases h3 : s.get (13, args 1, 0) = 1 <;> simp [h3]
  by_cases h4 : s.get (14, args 2, 0) = 1 <;> simp [h4]
  by_cases h5 : args 3 ≤ s.get (1, args 1, args 0) <;> simp [h5]
  by_cases h6 : s.get (17, args 2, 0) = 0 <;> simp [h6]
  by_cases h7 : args 3 ≤ s.get (0, args 1, 0) <;> simp [h7]
  by_cases h8 : s.get (1, args 1, args 0) = 115792089237316195423570985008687907853269984665640564039457584007913129639935 <;>
    simp [h5, h7, h8, Store.get_set] <;>
    by_cases h9 : (if args 2 = args 1 then s.get (0, args 1, 0) - args 3 else s.get (0, args 2, 0)) + args 3 < W256 <;>
    simp [h9]

/-- approve(sender, spender, amount) always completes and sets
allowance[sender][spender] to amount, nothing else. -/
theorem tip20_approve : ∀ o ∈ tip20.ops, o.name = "approve" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      (runOp tip20 o args arrs s).1 = .ok ∧ step tip20 o args arrs s = s.set (1, args 0, args 1) (args 2) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[4] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ]
  tip20_run
  simp

/-- permit(owner, spender, value, deadline): completes exactly when the
deadline has not passed, the signature is valid, the owner's root key is not
retired and its nonce is below u256::MAX; then the nonce counts up by one,
allowance[owner][spender] becomes value, and nothing else changes. -/
theorem tip20_permit : ∀ o ∈ tip20.ops, o.name = "permit" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (20, 0, 0) ≤ args 3 ∧ s.get (21, 0, 0) = 1 ∧ s.get (22, args 0, 0) = 0 ∧ s.get (8, args 0, 0) < MAX_U256) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s = (s.set (8, args 0, 0) (s.get (8, args 0, 0) + 1)).set (1, args 0, args 1) (args 2)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[5] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, MAX_U256]
  tip20_run
  by_cases h1 : s.get (20, 0, 0) ≤ args 3 <;> simp [h1]
  by_cases h2 : s.get (21, 0, 0) = 1 <;> simp [h2]
  by_cases h3 : s.get (22, args 0, 0) = 0 <;> simp [h3]
  by_cases h4 : s.get (8, args 0, 0) < 115792089237316195423570985008687907853269984665640564039457584007913129639935 <;> simp [h4]
  have : s.get (8, args 0, 0) + 1 < W256 := by unfold W256; omega
  simp [this]

/-- mint(sender, to, amount): completes exactly when sender holds
ISSUER_ROLE, the token is unpaused, to is a valid, mint-authorized,
non-reserved recipient, total_supply + amount fits u256 and stays within
supply_cap, and the credit fits u256; then total_supply and balance[to]
grow by amount and nothing else changes. -/
theorem tip20_mint : ∀ o ∈ tip20.ops, o.name = "mint" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (6, args 0, ISSUER_ROLE) = 1 ∧ s.get (4, 0, 0) = 0 ∧ s.get (16, args 1, 0) = 0 ∧
        s.get (15, args 1, 0) = 1 ∧ s.get (17, args 1, 0) = 0 ∧
        s.get (2, 0, 0) ≤ MAX_U256 ∧ args 2 ≤ MAX_U256 - s.get (2, 0, 0) ∧
        s.get (2, 0, 0) ≤ s.get (3, 0, 0) ∧ args 2 ≤ s.get (3, 0, 0) - s.get (2, 0, 0) ∧
        s.get (0, args 1, 0) + args 2 < W256) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s =
          (s.set (2, 0, 0) (s.get (2, 0, 0) + args 2)).set (0, args 1, 0) (s.get (0, args 1, 0) + args 2)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[6] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, MAX_U256, ISSUER_ROLE]
  tip20_run
  by_cases h1 : s.get (6, args 0, 0x114e74f6ea3bd819998f78687bfcb11b140da08e9b7d222fa9c1f1ba1f2aa122) = 1 <;> simp [h1]
  by_cases h2 : s.get (4, 0, 0) = 0 <;> simp [h2]
  by_cases h3 : s.get (16, args 1, 0) = 0 <;> simp [h3]
  by_cases h4 : s.get (15, args 1, 0) = 1 <;> simp [h4]
  by_cases h5 : s.get (17, args 1, 0) = 0 <;> simp [h5]
  by_cases h6 : s.get (2, 0, 0) ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 <;> simp [h6]
  by_cases h7 : args 2 ≤ 115792089237316195423570985008687907853269984665640564039457584007913129639935 - s.get (2, 0, 0) <;> simp [h7]
  by_cases h8 : s.get (2, 0, 0) ≤ s.get (3, 0, 0) <;> simp [h8]
  by_cases h9 : args 2 ≤ s.get (3, 0, 0) - s.get (2, 0, 0) <;> simp [h9]
  have : s.get (2, 0, 0) + args 2 < W256 := by unfold W256; omega
  simp [this, Store.get_set]
  all_goals (by_cases h10 : s.get (0, args 1, 0) + args 2 < W256 <;> simp [h10])

/-- burn(sender, amount): completes exactly when unpaused, sender holds
ISSUER_ROLE, and amount is at most balance[sender] and total_supply; then
both fall by amount and nothing else changes. -/
theorem tip20_burn : ∀ o ∈ tip20.ops, o.name = "burn" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (4, 0, 0) = 0 ∧ s.get (6, args 0, ISSUER_ROLE) = 1 ∧ args 1 ≤ s.get (0, args 0, 0) ∧
        args 1 ≤ s.get (2, 0, 0)) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s =
          (s.set (0, args 0, 0) (s.get (0, args 0, 0) - args 1)).set (2, 0, 0) (s.get (2, 0, 0) - args 1)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[8] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, ISSUER_ROLE]
  tip20_run
  by_cases h1 : s.get (4, 0, 0) = 0 <;> simp [h1]
  by_cases h2 : s.get (6, args 0, 0x114e74f6ea3bd819998f78687bfcb11b140da08e9b7d222fa9c1f1ba1f2aa122) = 1 <;> simp [h2]
  by_cases h3 : args 1 ≤ s.get (0, args 0, 0) <;> simp [h3, Store.get_set]
  all_goals (by_cases h4 : args 1 ≤ s.get (2, 0, 0) <;> simp [h4])

/-- burn_blocked(sender, from, amount): completes exactly when unpaused,
sender holds BURN_BLOCKED_ROLE, from is not protected and TIP-403 blocks it
from sending, and amount is at most balance[from] and total_supply; then
both fall by amount and nothing else changes. -/
theorem tip20_burn_blocked : ∀ o ∈ tip20.ops, o.name = "burn_blocked" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (4, 0, 0) = 0 ∧ s.get (6, args 0, BURN_BLOCKED_ROLE) = 1 ∧ s.get (18, args 1, 0) = 0 ∧
        s.get (13, args 1, 0) = 0 ∧ args 2 ≤ s.get (0, args 1, 0) ∧ args 2 ≤ s.get (2, 0, 0)) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s =
          (s.set (0, args 1, 0) (s.get (0, args 1, 0) - args 2)).set (2, 0, 0) (s.get (2, 0, 0) - args 2)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[10] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, BURN_BLOCKED_ROLE]
  tip20_run
  by_cases h1 : s.get (4, 0, 0) = 0 <;> simp [h1]
  by_cases h2 : s.get (6, args 0, 0x7408fdc0d31c7bcb349eab611f5d1168acd4303574993f8cdc98b1cd18c41cae) = 1 <;> simp [h2]
  by_cases h3 : s.get (18, args 1, 0) = 0 <;> simp [h3]
  by_cases h4 : s.get (13, args 1, 0) = 0 <;> simp [h4]
  by_cases h5 : args 2 ≤ s.get (0, args 1, 0) <;> simp [h5, Store.get_set]
  all_goals (by_cases h6 : args 2 ≤ s.get (2, 0, 0) <;> simp [h6])

/-- burn_at(sender, from, amount): completes exactly when unpaused, sender
holds BURN_AT_ROLE, from is not protected, and amount is at most
balance[from] and total_supply; then both fall by amount and nothing else
changes. -/
theorem tip20_burn_at : ∀ o ∈ tip20.ops, o.name = "burn_at" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (4, 0, 0) = 0 ∧ s.get (6, args 0, BURN_AT_ROLE) = 1 ∧ s.get (18, args 1, 0) = 0 ∧
        args 2 ≤ s.get (0, args 1, 0) ∧ args 2 ≤ s.get (2, 0, 0)) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s =
          (s.set (0, args 1, 0) (s.get (0, args 1, 0) - args 2)).set (2, 0, 0) (s.get (2, 0, 0) - args 2)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[11] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, BURN_AT_ROLE]
  tip20_run
  by_cases h1 : s.get (4, 0, 0) = 0 <;> simp [h1]
  by_cases h2 : s.get (6, args 0, 0x39f6ee57cf2acaf8eab1056c2dcc3068f1f3d6a61e4777cf2bfdad7b1df90a27) = 1 <;> simp [h2]
  by_cases h3 : s.get (18, args 1, 0) = 0 <;> simp [h3]
  by_cases h5 : args 2 ≤ s.get (0, args 1, 0) <;> simp [h5, Store.get_set]
  all_goals (by_cases h6 : args 2 ≤ s.get (2, 0, 0) <;> simp [h6])

/-- pause(sender) completes exactly when sender holds PAUSE_ROLE, and sets paused. -/
theorem tip20_pause : ∀ o ∈ tip20.ops, o.name = "pause" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔ s.get (6, args 0, PAUSE_ROLE) = 1) ∧
      ((runOp tip20 o args arrs s).1 = .ok → step tip20 o args arrs s = s.set (4, 0, 0) 1) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[13] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, PAUSE_ROLE]
  tip20_run
  by_cases h1 : s.get (6, args 0, 0x139c2898040ef16910dc9f44dc697df79363da767d8bc92f2e310312b816e46d) = 1 <;> simp [h1]

/-- unpause(sender) completes exactly when sender holds UNPAUSE_ROLE, and clears paused. -/
theorem tip20_unpause : ∀ o ∈ tip20.ops, o.name = "unpause" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔ s.get (6, args 0, UNPAUSE_ROLE) = 1) ∧
      ((runOp tip20 o args arrs s).1 = .ok → step tip20 o args arrs s = s.set (4, 0, 0) 0) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[14] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, UNPAUSE_ROLE]
  tip20_run
  by_cases h1 : s.get (6, args 0, 0x265b220c5a8891efdd9e1b1b7fa72f257bd5169f8d87e319cf3dad6ff52b94ae) = 1 <;> simp [h1]

/-- set_supply_cap(sender, cap) completes exactly when sender holds
DEFAULT_ADMIN_ROLE and total_supply <= cap <= u128::MAX, and sets the cap. -/
theorem tip20_set_supply_cap : ∀ o ∈ tip20.ops, o.name = "set_supply_cap" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (6, args 0, DEFAULT_ADMIN_ROLE) = 1 ∧ s.get (2, 0, 0) ≤ args 1 ∧ args 1 < W128) ∧
      ((runOp tip20 o args arrs s).1 = .ok → step tip20 o args arrs s = s.set (3, 0, 0) (args 1)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[12] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, DEFAULT_ADMIN_ROLE]
  tip20_run
  by_cases h1 : s.get (6, args 0, 0) = 1 <;> simp [h1]
  by_cases h2 : s.get (2, 0, 0) ≤ args 1 <;> simp [h2]
  have hw : args 1 ≤ 340282366920938463463374607431768211455 ↔ args 1 < W128 := by unfold W128; omega
  by_cases h3 : args 1 ≤ 340282366920938463463374607431768211455 <;> simp [h3] <;> omega

/-- grant_role(sender, role, account) completes exactly when sender holds
role's admin role, and sets roles[account][role]. -/
theorem tip20_grant_role : ∀ o ∈ tip20.ops, o.name = "grant_role" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔ s.get (6, args 0, s.get (7, args 1, 0)) = 1) ∧
      ((runOp tip20 o args arrs s).1 = .ok → step tip20 o args arrs s = s.set (6, args 2, args 1) 1) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[22] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ]
  tip20_run
  by_cases h1 : s.get (6, args 0, s.get (7, args 1, 0)) = 1 <;> simp [h1]

/-- revoke_role(sender, role, account) completes exactly when sender holds
role's admin role, and clears roles[account][role]. -/
theorem tip20_revoke_role : ∀ o ∈ tip20.ops, o.name = "revoke_role" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔ s.get (6, args 0, s.get (7, args 1, 0)) = 1) ∧
      ((runOp tip20 o args arrs s).1 = .ok → step tip20 o args arrs s = s.set (6, args 2, args 1) 0) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[23] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ]
  tip20_run
  by_cases h1 : s.get (6, args 0, s.get (7, args 1, 0)) = 1 <;> simp [h1]

/-- renounce_role(sender, role) completes exactly when sender holds role,
and clears only roles[sender][role]. -/
theorem tip20_renounce_role : ∀ o ∈ tip20.ops, o.name = "renounce_role" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔ s.get (6, args 0, args 1) = 1) ∧
      ((runOp tip20 o args arrs s).1 = .ok → step tip20 o args arrs s = s.set (6, args 0, args 1) 0) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[24] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ]
  tip20_run
  by_cases h1 : s.get (6, args 0, args 1) = 1 <;> simp [h1]

/-- set_role_admin(sender, role, admin_role) completes exactly when sender
holds role's current admin role, and sets role_admins[role]. -/
theorem tip20_set_role_admin : ∀ o ∈ tip20.ops, o.name = "set_role_admin" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      ((runOp tip20 o args arrs s).1 = .ok ↔ s.get (6, args 0, s.get (7, args 1, 0)) = 1) ∧
      ((runOp tip20 o args arrs s).1 = .ok → step tip20 o args arrs s = s.set (7, args 1, 0) (args 2)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[25] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ]
  tip20_run
  by_cases h1 : s.get (6, args 0, s.get (7, args 1, 0)) = 1 <;> simp [h1]

/-- claim_rewards(sender): completes exactly when unpaused, TIP-403 lets the
token send and sender receive, and the payout's credit fits u256. It pays
p = min(reward_balance[sender], balance[TOKEN]) from the token's own
balance to sender, lowers reward_balance[sender] by p, and changes nothing
else. -/
theorem tip20_claim_rewards : ∀ o ∈ tip20.ops, o.name = "claim_rewards" →
    ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      let p := if s.get (12, args 0, 0) ≤ s.get (0, TOKEN, 0) then s.get (12, args 0, 0) else s.get (0, TOKEN, 0)
      let B := (s.set (12, args 0, 0) (s.get (12, args 0, 0) - p)).set (0, TOKEN, 0) (s.get (0, TOKEN, 0) - p)
      ((runOp tip20 o args arrs s).1 = .ok ↔
        s.get (4, 0, 0) = 0 ∧ s.get (13, TOKEN, 0) = 1 ∧ s.get (14, args 0, 0) = 1 ∧ B.get (0, args 0, 0) + p < W256) ∧
      ((runOp tip20 o args arrs s).1 = .ok →
        step tip20 o args arrs s = B.set (0, args 0, 0) (B.get (0, args 0, 0) + p)) := by
  intro o ho hn args arrs s
  obtain rfl : o = tip20.ops[21] := Option.some.inj ((tip20_op ho hn).symm.trans rfl)
  simp only [tip20, List.getElem_cons_zero, List.getElem_cons_succ, TOKEN]
  tip20_run
  by_cases h1 : s.get (4, 0, 0) = 0 <;> simp [h1]
  by_cases h2 : s.get (13, 0x20c0000000000000000000000000000000000001, 0) = 1 <;> simp [h2]
  by_cases h3 : s.get (14, args 0, 0) = 1 <;> simp [h3]
  by_cases h4 : s.get (12, args 0, 0) ≤ s.get (0, 0x20c0000000000000000000000000000000000001, 0) <;>
    simp [h4, Store.get_set, upd]
  · by_cases h5 : (if args 0 = 0x20c0000000000000000000000000000000000001 then
        s.get (0, 0x20c0000000000000000000000000000000000001, 0) - s.get (12, args 0, 0) else s.get (0, args 0, 0)) +
        s.get (12, args 0, 0) < W256 <;> simp [h5]
  · have h4' : s.get (0, 0x20c0000000000000000000000000000000000001, 0) ≤ s.get (12, args 0, 0) := by omega
    simp [h4', Store.get_set, upd]
    by_cases h5 : (if args 0 = 0x20c0000000000000000000000000000000000001 then 0 else s.get (0, args 0, 0)) +
        s.get (0, 0x20c0000000000000000000000000000000000001, 0) < W256 <;> simp [h5]

end Invariants.Tip20

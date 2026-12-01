/-
  Stablecoin DEX (examples/precompiles/stablecoin_dex.tl and
  stablecoin_dex_node.tl): a placed order's remaining amounts, escrow, maker
  and flip flag never rise, so an order's escrow only drains; a book's
  position is written once; the node module's balances only fall. Proved
  over the Lean semantics of the specs' ops (Ledger.Specs.stablecoin_dex and
  stablecoin_dex_node, bound to the sources by sha256) with Invariants.Chk's
  checker. Escrow conservation itself (sum(ask_rem) == ask_total,
  sum(bid_escrow) == bid_total) is Invariants.stablecoin_dex_base_escrow and
  quote_escrow.
-/
import Invariants.Policy.Chk
import Ledger.Specs.stablecoin_dex
import Ledger.Specs.stablecoin_dex_node

open Ledger Ledger.Specs Invariants.Chk

namespace Invariants.Dex

/-- The DEX's states the theorems name, by index. -/
theorem stablecoin_dex_states :
    stablecoin_dex.stateIdx "ask_rem" = 4 ∧ stablecoin_dex.stateIdx "bid_rem" = 5 ∧
    stablecoin_dex.stateIdx "bid_escrow" = 6 ∧ stablecoin_dex.stateIdx "order_maker" = 9 ∧
    stablecoin_dex.stateIdx "order_flip" = 10 ∧ stablecoin_dex.stateIdx "order_seq" = 11 ∧
    stablecoin_dex.stateIdx "book_pos" = 13 ∧ stablecoin_dex_node.stateIdx "balances" = 3 := by
  decide +kernel

/-- stablecoin_dex.tl invariant books_bound, as tlc run checks it: the book count fits u32. -/
theorem stablecoin_dex_books_bound :
    Kept stablecoin_dex (fun s => (stablecoin_dex.inv "books_bound").holds s = true) :=
  kept_invX stablecoin_dex "books_bound" false (by decide +kernel)

/-- The check behind the order theorems, decided once: no op lowers the
order sequence, and no op raises an order's ask remaining, bid remaining,
bid escrow, maker flag or flip flag at an id below the sequence. -/
theorem stablecoin_dex_orders_chk :
    stablecoin_dex.ops.all (opX [(1, .scalar 11)] 0 false true false
      [(4, .down), (5, .down), (6, .down), (9, .down), (10, .down)] [.sym 0]) = true := by decide +kernel

/-- Placed orders only drain: every op leaves the ask remaining (ask_rem),
bid remaining (bid_rem), bid escrow (bid_escrow), maker (order_maker) and
flip flag (order_flip) of every id below order_seq at most what they were.
Only fills and cancels touch a placed order, and they lower it; a new order
takes an id at or past the sequence. -/
theorem stablecoin_dex_orders_down :
    ∀ o ∈ stablecoin_dex.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (id b : Nat),
      id < s.get (11, 0, 0) → ∀ st ∈ [4, 5, 6, 9, 10],
        (step stablecoin_dex o args arrs s).get (st, id, b) ≤ s.get (st, id, b) := by
  intro o ho args arrs s id b hid st hst
  have fr := kept_frozen stablecoin_dex _ _ _ _ _ _ _ rfl stablecoin_dex_orders_chk o ho args arrs s
  have hb : Below [(1, .scalar 11)] [.sym 0] s id :=
    ⟨.sym 0, by simp, by simpa [thrVal, rho0, LItem.nval] using hid⟩
  have hm : (st, Mode.down) ∈ [(4, Mode.down), (5, .down), (6, .down), (9, .down), (10, .down)] := by
    simp only [List.mem_cons, List.not_mem_nil, or_false] at hst ⊢
    rcases hst with rfl | rfl | rfl | rfl | rfl <;> simp
  exact (fr st .down id b hm).2.1 rfl hb

/-- No op lowers the order sequence (the step invariant seq_mono, from the same check). -/
theorem stablecoin_dex_seq_up :
    ∀ o ∈ stablecoin_dex.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      s.get (11, 0, 0) ≤ (step stablecoin_dex o args arrs s).get (11, 0, 0) := by
  intro o ho args arrs s
  have := kept_upX stablecoin_dex [(1, .scalar 11)] false _ _ rfl stablecoin_dex_orders_chk o ho args arrs s
  simp only [linVal, LItem.val] at this; omega

/-- Over any sequence of the DEX's ops: a placed order (its id is below the
sequence) never gains remaining, escrow, maker or flip; whatever bounds it
now bounds it for good. -/
theorem stablecoin_dex_orders_forever (id b st v : Nat) (hst : st ∈ [4, 5, 6, 9, 10]) :
    ∀ (xs : List (Op × (Nat → Nat) × (Nat → List Nat))) (s : Store), (∀ x ∈ xs, x.1 ∈ stablecoin_dex.ops) →
      id < s.get (11, 0, 0) → s.get (st, id, b) ≤ v →
      id < (run stablecoin_dex xs s).get (11, 0, 0) ∧ (run stablecoin_dex xs s).get (st, id, b) ≤ v := by
  intro xs s hx h1 h2
  exact kept_run stablecoin_dex (fun s => id < s.get (11, 0, 0) ∧ s.get (st, id, b) ≤ v)
    (fun o ho args arrs s ⟨ha, hb⟩ =>
      ⟨Nat.lt_of_lt_of_le ha (stablecoin_dex_seq_up o ho args arrs s),
       Nat.le_trans (stablecoin_dex_orders_down o ho args arrs s id b ha st hst) hb⟩)
    xs s hx ⟨h1, h2⟩

/-- The check behind book_once, decided once: a book_pos cell is only written while it is 0. -/
theorem stablecoin_dex_book_chk :
    stablecoin_dex.ops.all (opX [] 0 false true false [(13, .once)] []) = true := by decide +kernel

/-- stablecoin_dex.tl step invariant book_once[k] (book_pos[k] == old(book_pos[k])
when old(book_pos[k]) >= 1): a book's position, once set, never changes. -/
theorem stablecoin_dex_book_once :
    ∀ o ∈ stablecoin_dex.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (k b : Nat),
      1 ≤ s.get (13, k, b) → (step stablecoin_dex o args arrs s).get (13, k, b) = s.get (13, k, b) := by
  intro o ho args arrs s k b hk
  have fr := kept_frozen stablecoin_dex _ _ _ _ _ _ _ rfl stablecoin_dex_book_chk o ho args arrs s
  exact (fr 13 .once k b (by simp)).2.2.1 rfl hk

/-- The check behind balance_down, decided once: no write raises a balances cell. -/
theorem stablecoin_dex_node_balance_chk :
    stablecoin_dex_node.ops.all (opX [] 0 false true false [(3, .anti)] []) = true := by decide +kernel

/-- stablecoin_dex_node.tl step invariant balance_down[u][t]
(balances[u][t] <= old(balances[u][t])): the node module's ops never raise a
DEX balance (only withdraw moves one, down). -/
theorem stablecoin_dex_node_balance_down :
    ∀ o ∈ stablecoin_dex_node.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (u t : Nat),
      (step stablecoin_dex_node o args arrs s).get (3, u, t) ≤ s.get (3, u, t) := by
  intro o ho args arrs s u t
  have fr := kept_frozen stablecoin_dex_node _ _ _ _ _ _ _ rfl stablecoin_dex_node_balance_chk o ho args arrs s
  exact (fr 3 .anti u t (by simp)).2.2.2 rfl

end Invariants.Dex


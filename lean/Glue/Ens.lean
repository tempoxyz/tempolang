/-
  The corollary: np_t20_consume meets tip20.tl's transfer_from allowance
  clauses (Ledger.Clauses.tip20, op 2, ensures 0 and 1), read with from =
  owner, sender = spender and amount = the word at amount: when it returns
  Ok, the store it leaves satisfies both against the store before.
-/
import Glue.Consume
import Ledger.Clauses.tip20

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0 Ledger

theorem spent_get_lt {S : Store} {c : Cell} {a : Nat} (h : S.get c < 2 ^ 256 - 1) :
    (spent S c a).get c = S.get c - a := by
  rw [spent, if_neg (by omega), Store.get_set, if_pos rfl]

theorem spent_get_max {S : Store} {c : Cell} {a : Nat} (h : S.get c = 2 ^ 256 - 1) :
    (spent S c a).get c = 2 ^ 256 - 1 := by
  rw [spent, if_pos h, h]

/-- transfer_from's ensures 0 and 1 hold between S and the spent store. -/
theorem spent_ens (S : Store) (args : Nat → Nat) :
    ((Ledger.Clauses.tip20.getD 2 default).ens.getD 0 default).Holds S (spent S (allowCell (args 1) (args 0)) (args 3)) args ∧
    ((Ledger.Clauses.tip20.getD 2 default).ens.getD 1 default).Holds S (spent S (allowCell (args 1) (args 0)) (args 3)) args := by
  have e : ((1, args 1, args 0) : Cell) = allowCell (args 1) (args 0) := rfl
  simp only [Ledger.Clauses.tip20, List.getD_cons_zero, List.getD_cons_succ, Ens.Holds, CAtom, cev, cread, OLD,
    List.forall_mem_cons, List.forall_mem_nil, List.not_mem_nil, Cmp.holds, implies_true, and_true, true_implies,
    decide_eq_true_eq, Nat.reduceLeDiff, Nat.not_le, ite_true, ite_false, Nat.reduceSub, List.mem_nil_iff,
    false_implies, forall_const, ↓reduceIte, e]
  constructor
  · intro hlt
    exact spent_get_lt (by omega)
  · intro heq
    exact spent_get_max (by omega)

set_option maxHeartbeats 4000000 in
/-- np_t20_consume meets transfer_from's allowance clauses: when it returns Ok, the store it leaves
satisfies tip20.tl's transfer_from ensures 0 and 1 against the store before, for from = owner,
sender = spender and amount the word at amount. -/
theorem consume_ens {E : Env} (C : Cx E) {amount : Word} (H : Hosts E (Cw C amount.toNat)) (s : State)
    (S : Store) (tok o20 sp20 : Word) (hR : H.Rel tok s.mem S) (ha : InData E amount.toNat 32)
    (h0 : amount.toNat + 32 ≤ C.tw' 0 ∨ C.tw' 0 + 32 ≤ amount.toNat)
    (h5 : amount.toNat + 32 ≤ C.tb' 5 ∨ C.tb' 5 + 32 ≤ amount.toNat)
    (h6 : amount.toNat + 32 ≤ C.tb' 6 ∨ C.tb' 6 + 32 ≤ amount.toNat)
    (hdep : s.depth + 5 ≤ maxDepth) (args : Nat → Nat) (hfrom : args 1 = beN s.mem o20.toNat 20)
    (hsender : args 0 = beN s.mem sp20.toNat 20) (hamount : args 3 = W s.mem amount.toNat) :
    Wp E (.call "np_t20_consume" [tok, o20, sp20, amount]) s (fun out τ => ∃ r, out = .ok r ∧
      ∃ m, τ = { s with mem := m } ∧
      (r = 0 → ∃ S', H.Rel tok m S' ∧
        ((Ledger.Clauses.tip20.getD 2 default).ens.getD 0 default).Holds S S' args ∧
        ((Ledger.Clauses.tip20.getD 2 default).ens.getD 1 default).Holds S S' args)) := by
  refine (consume_spec C H s S tok o20 sp20 hR ha h0 h5 h6 hdep).mono ?_
  rintro o τ ⟨r, rfl, m, rfl, hok, -⟩
  refine ⟨r, rfl, m, rfl, fun hr => ?_⟩
  obtain ⟨-, hRel⟩ := hok hr
  rw [← hfrom, ← hsender, ← hamount] at hRel
  exact ⟨_, hRel, spent_ens S args⟩

end Glue

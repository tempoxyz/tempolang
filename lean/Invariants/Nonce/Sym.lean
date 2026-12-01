/-
  Weakest preconditions for one op of a spec, for theorems that a write
  test or a linear form cannot state: what a completed op establishes,
  which ops revert from which states, and keyed step invariants whose
  writes are not all += / -= / a constant.

  wpB u body Q c holds when every completion of body from c ends in a
  context where Q holds (wp_sound). It is a definition by the body's
  syntax, so on a concrete op's AST it unfolds (sym_simp) to a conjunction
  of implications from the path's facts (its requires, its branch
  conditions, its reads) to Q at the path's final state, with no
  existentials: each statement's result is substituted into the next.
-/
import Lean.Elab.Tactic
import Ledger.Kept

namespace Ledger.Sym

mutual
def wpS (u : Nat → Bool) : Stmt → (Ctx → Prop) → Ctx → Prop
  | .require cs _, Q, c => evalCond c cs = .ok true → Q c
  | .letL i e, Q, c => ∀ v, c.eval e = .ok v → Q { c with locs := upd c.locs i v }
  | .assign st k0 k1 aop e, Q, c =>
      ∀ v, c.eval e = .ok v → ∀ a, c.eval k0 = .ok a → ∀ b, c.eval k1 = .ok b →
        ∀ nv, aop.apply (c.store.get (st, a, b)) v = .ok nv → ¬(u st = true ∧ W128 ≤ nv) →
          Q { c with store := c.store.set (st, a, b) nv, writes := c.writes + 1 }
  | .ite cs t f, Q, c =>
      (evalCond c cs = .ok true → wpB u t Q c) ∧ (evalCond c cs = .ok false → wpB u f Q c)
  | .forIn ep ap body, Q, c => ∀ c', execS u (.forIn ep ap body) c = .ok c' → Q c'
  | .walk ep head next ns body, Q, c => ∀ c', execS u (.walk ep head next ns body) c = .ok c' → Q c'
def wpB (u : Nat → Bool) : List Stmt → (Ctx → Prop) → Ctx → Prop
  | [], Q, c => Q c
  | s :: r, Q, c => wpS u s (wpB u r Q) c
end

mutual
theorem wpS_sound (u : Nat → Bool) : ∀ (s : Stmt) (Q : Ctx → Prop) (c c' : Ctx),
    wpS u s Q c → execS u s c = .ok c' → Q c'
  | .require cs n, Q, c, c', hw, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨b, hb, h⟩ := h
    cases b <;> simp at h
    subst h; exact hw hb
  | .letL i e, Q, c, c', hw, h => by
    simp only [execS, bind_ok, Except.ok.injEq] at h
    obtain ⟨v, hv, h⟩ := h
    subst h; exact hw v hv
  | .assign st k0 k1 aop e, Q, c, c', hw, h => by
    simp only [execS] at h
    obtain ⟨v, a, b, nv, hv, ha, hb, hnv, hu, rfl⟩ := assignStep_ok h
    exact hw v hv a ha b hb nv hnv hu
  | .ite cs t f, Q, c, c', hw, h => by
    simp only [execS, bind_ok] at h
    obtain ⟨b, hb, h⟩ := h
    cases b
    · exact wpB_sound u f Q c c' (hw.2 hb) (by simpa using h)
    · exact wpB_sound u t Q c c' (hw.1 hb) (by simpa using h)
  | .forIn ep ap body, Q, c, c', hw, h => hw c' h
  | .walk ep head next ns body, Q, c, c', hw, h => hw c' h
theorem wpB_sound (u : Nat → Bool) : ∀ (ss : List Stmt) (Q : Ctx → Prop) (c c' : Ctx),
    wpB u ss Q c → execB u ss c = .ok c' → Q c'
  | [], Q, c, c', hw, h => by
    simp only [execB, Except.ok.injEq] at h; subst h; exact hw
  | s :: r, Q, c, c', hw, h => by
    simp only [execB, bind_ok] at h
    obtain ⟨c1, h1, h2⟩ := h
    exact wpB_sound u r Q c1 c' (wpS_sound u s _ c c1 hw h1) h2
end

/-- The context an op starts in. -/
abbrev ctx0 (s : Store) (args : Nat → Nat) (arrs : Nat → List Nat) : Ctx :=
  { store := s, args, locs := fun _ => 0, arrs, writes := 0 }

/-- What an op's weakest precondition gives: Q of the state after the op,
when Q holds before it (a revert or fault leaves the state as it was). -/
theorem step_of_wp {sp : Spec} {o : Op} {args : Nat → Nat} {arrs : Nat → List Nat} {s : Store}
    {Q : Store → Prop} (hw : wpB sp.u128 o.body (fun c => Q c.store) (ctx0 s args arrs)) (hs : Q s) :
    Q (step sp o args arrs s) := by
  unfold step runOp
  split
  · rename_i c hc; exact wpB_sound _ _ _ _ c hw hc
  · exact hs

/-- A relation between the state before and after an op, from its wp (and
reflexivity, for a revert or a fault). -/
theorem rel_of_wp {sp : Spec} {o : Op} {args : Nat → Nat} {arrs : Nat → List Nat} {s : Store}
    {R : Store → Prop} (hw : wpB sp.u128 o.body (fun c => R c.store) (ctx0 s args arrs)) (hs : R s) :
    R (step sp o args arrs s) := step_of_wp hw hs

/-- A completed op satisfies Q. -/
theorem ok_of_wp {sp : Spec} {o : Op} {args : Nat → Nat} {arrs : Nat → List Nat} {s : Store}
    {Q : Store → Prop} (hw : wpB sp.u128 o.body (fun c => Q c.store) (ctx0 s args arrs))
    (hok : (runOp sp o args arrs s).1 = .ok) : Q (step sp o args arrs s) := by
  unfold step runOp at *
  split at hok
  · rename_i c hc; simp only [hc]; exact wpB_sound _ _ _ _ c hw hc
  · simp at hok

/-- An op whose every path is refused reverts or faults: it does not
complete and leaves the state as it was. -/
theorem stop_of_wp {sp : Spec} {o : Op} {args : Nat → Nat} {arrs : Nat → List Nat} {s : Store}
    (hw : wpB sp.u128 o.body (fun _ => False) (ctx0 s args arrs)) :
    (runOp sp o args arrs s).1 ≠ .ok ∧ step sp o args arrs s = s := by
  unfold step runOp
  split
  · rename_i c hc; exact (wpB_sound _ _ _ _ c hw hc).elim
  · exact ⟨by simp, rfl⟩

theorem ok_bind {α β : Type} {a : α} {f : α → Except Stop β} : (Except.ok a >>= f) = f a := rfl

theorem ite_ok_okfalse {p : Prop} [Decidable p] {x : Except Stop Bool} :
    ((if p then x else .ok false) = .ok true) ↔ p ∧ x = .ok true := by
  by_cases h : p <;> simp [h]

theorem ite_ok_okfalse' {p : Prop} [Decidable p] {x : Except Stop Bool} :
    ((if p then x else .ok false) = .ok false) ↔ ¬p ∨ (p ∧ x = .ok false) := by
  by_cases h : p <;> simp [h]

theorem ite_ok_err {α : Type} {p : Prop} [Decidable p] {a b : α} {e : Stop} :
    ((if p then .ok a else .error e : Except Stop α) = .ok b) ↔ a = b ∧ p := by
  by_cases h : p <;> simp [h]

theorem ite_err_ok {α : Type} {p : Prop} [Decidable p] {a b : α} {e : Stop} :
    ((if p then .error e else .ok a : Except Stop α) = .ok b) ↔ a = b ∧ ¬p := by
  by_cases h : p <;> simp [h]

theorem ok_ok {α : Type} {a b : α} : (Except.ok a : Except Stop α) = .ok b ↔ a = b := by simp

theorem err_ok {α : Type} {e : Stop} {b : α} : (Except.error e : Except Stop α) = .ok b ↔ False := by simp

theorem bind_ok' {α β : Type} {x : Except Stop α} {f : α → Except Stop β} {b : β} :
    (x >>= f) = .ok b ↔ ∃ a, x = .ok a ∧ f a = .ok b := bind_ok

/-- Every state of the spec is a plain u256 cell (no u128 bound). -/
theorem u128_false (sp : Spec) (h : sp.states.all (fun d => !d.u128) = true) : sp.u128 = fun _ => false := by
  funext st
  unfold Spec.u128
  split
  · rename_i d hd
    have hm : d ∈ sp.states := List.mem_of_getElem? hd
    have := List.all_eq_true.mp h d hm
    simpa using this
  · rfl

end Ledger.Sym

/-- Unfold an op's weakest precondition on its concrete AST: statements,
conditions, expressions and writes, down to implications from each path's
facts to the postcondition at the path's final state. -/
macro "sym_simp" loc:(Lean.Parser.Tactic.location)? : tactic =>
  `(tactic| ((try dsimp only [Ledger.Sym.ctx0] $[$loc]?); simp only [Ledger.Sym.wpB, Ledger.Sym.wpS,
      Ledger.evalCond, Ledger.Ctx.eval, Ledger.evalE, Ledger.Sym.ok_bind, Ledger.Sym.bind_ok',
      Ledger.Sym.ite_ok_okfalse, Ledger.Sym.ite_ok_okfalse', Ledger.Sym.ite_ok_err, Ledger.Sym.ite_err_ok,
      Ledger.Sym.ok_ok, Ledger.Sym.err_ok, Ledger.Cmp.holds, Ledger.AOp.apply, decide_eq_true_eq, Bool.false_and,
      Bool.false_eq_true, ↓reduceIte, Ledger.upd, Bool.true_eq_false,
      and_false, false_and, or_false, false_or, ne_eq, Classical.not_not, forall_exists_index, and_imp, or_imp,
      forall_eq', forall_eq, forall_and, implies_true, imp_false, true_implies, false_implies,
      and_true, true_and, not_false_eq_true, not_true_eq_false, and_self] $[$loc]?))

/-- Read cells through the writes of a path: (s.set c v).get d. -/
macro "cells_simp" loc:(Lean.Parser.Tactic.location)? : tactic =>
  `(tactic| simp (config := { decide := true }) only [Ledger.Store.get_set, Prod.mk.injEq, true_and, and_true,
      false_and, and_false, ↓reduceIte, ite_true, ite_false, ne_eq, not_false_eq_true] $[$loc]?)

open Lean Meta Elab Tactic in
/-- Split every conjunction among the hypotheses. -/
elab "split_ands" : tactic => do
  for _ in [0:256] do
    let g ← getMainGoal
    let found ← g.withContext do
      let lctx ← getLCtx
      lctx.findDeclM? fun d => do
        if d.isImplementationDetail then return none
        let t ← instantiateMVars d.type
        if t.isAppOfArity ``And 2 then return some d.fvarId else return none
    match found with
    | none => return
    | some fv =>
      let gs ← g.cases fv
      replaceMainGoal (gs.toList.map (·.mvarId))

/-- Close each path: split the postcondition's cell reads by key, then
linear arithmetic over the path's facts. -/
macro "sym_close" : tactic =>
  `(tactic| (and_intros <;> intros <;> (repeat' split) <;> split_ands <;> (try subst_vars) <;> omega))

/-- The whole pipeline on an unfolded op body. -/
macro "sym_wp" : tactic => `(tactic| (sym_simp <;> (try cells_simp) <;> (try sym_simp) <;> sym_close))

/-- Case on the ops of a spec: ho : o ∈ [..] unfolded to one goal per op. -/
macro "ops_cases " ho:ident : tactic =>
  `(tactic| (simp only [List.mem_cons, List.not_mem_nil, or_false] at $ho:ident;
             repeat' (first | (rcases $ho:ident with h | $ho:ident) | subst $ho:ident);
             all_goals (try subst_vars)))


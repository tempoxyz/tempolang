/-
  Guards: what an op checks before it does anything, as facts about the
  state it started from. An op's leading requires (the require statements
  its body opens with, before any let, write or branch) run against the
  op's starting state, and the op completes only if every atom of them
  held there (leadReqs_hold). Decided tests over a spec's AST build on it,
  for every op at once:

  - guardedTest sp t as: every op passes the write test t (Ledger.Frame's
    monoTest v: no write lowers state v; antiTest v: none raises it) or
    opens with a require of one of the atoms as; guardedAnyTest sp v as:
    every op writes no cell of state v or opens so. Then an op that lowers
    (raises, changes) a cell of v completed with one of the atoms true in
    the state it started from (guarded_lower, guarded_raise, guarded_change).
  - namedTest sp n a: sp has an op named n and every op named n opens with
    a require of a (named_guard).
  - firstParam o n: the op's first parameter is named n; the theorems'
    atoms read argument 0, the caller where it is named sender.
-/
import Ledger.Frame

namespace Invariants.Tip20

open Ledger

/-- The atoms of the requires an op body opens with. -/
def leadReqs : List Stmt → List Atom
  | .require cs _ :: rest => cs ++ leadReqs rest
  | _ => []

/-- Atom a holds in state s on arguments args, as an op's opening require
evaluates it (no locals bound yet). -/
def AtomAt (s : Store) (args : Nat → Nat) (a : Atom) : Prop :=
  ∃ x y, evalE s args (fun _ => 0) a.l = .ok x ∧ evalE s args (fun _ => 0) a.r = .ok y ∧
    a.op.holds x y = true

theorem evalCond_true (c : Ctx) : ∀ (cs : List Atom), evalCond c cs = .ok true →
    ∀ a ∈ cs, ∃ x y, c.eval a.l = .ok x ∧ c.eval a.r = .ok y ∧ a.op.holds x y = true
  | [], _, a, ha => by cases ha
  | b :: rest, h, a, ha => by
    simp only [evalCond, bind_ok] at h
    obtain ⟨x, hx, y, hy, h⟩ := h
    split at h
    · rename_i hb
      rcases List.mem_cons.mp ha with rfl | ha
      · exact ⟨x, y, hx, hy, hb⟩
      · exact evalCond_true c rest h a ha
    · cases h

theorem leadReqs_hold (u : Nat → Bool) : ∀ (body : List Stmt) (c c' : Ctx), execB u body c = .ok c' →
    ∀ a ∈ leadReqs body, ∃ x y, c.eval a.l = .ok x ∧ c.eval a.r = .ok y ∧ a.op.holds x y = true
  | [], _, _, _, a, ha => by simp [leadReqs] at ha
  | .require cs n :: rest, c, c', h, a, ha => by
    simp only [execB, execS, bind_ok] at h
    obtain ⟨c1, ⟨b, hb, h1⟩, h2⟩ := h
    cases b
    · simp at h1
    · simp only [ite_true, Except.ok.injEq] at h1
      subst h1
      simp only [leadReqs, List.mem_append] at ha
      rcases ha with ha | ha
      · exact evalCond_true c cs hb a ha
      · exact leadReqs_hold u rest c c' h2 a ha
  | .letL _ _ :: _, _, _, _, a, ha => by simp [leadReqs] at ha
  | .assign _ _ _ _ _ :: _, _, _, _, a, ha => by simp [leadReqs] at ha
  | .ite _ _ _ :: _, _, _, _, a, ha => by simp [leadReqs] at ha
  | .forIn _ _ _ :: _, _, _, _, a, ha => by simp [leadReqs] at ha
  | .walk _ _ _ _ _ :: _, _, _, _, a, ha => by simp [leadReqs] at ha

/-- An op that completes held every atom of its leading requires in the
state it started from. -/
theorem runOp_ok_guard (sp : Spec) (o : Op) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : (runOp sp o args arrs s).1 = .ok) : ∀ a ∈ leadReqs o.body, AtomAt s args a := by
  unfold runOp at h
  split at h
  · rename_i c hc
    intro a ha
    exact leadReqs_hold sp.u128 o.body _ c hc a ha
  · cases h

/-- An op that changed the state completed. -/
theorem runOp_ok_of_ne (sp : Spec) (o : Op) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : step sp o args arrs s ≠ s) : (runOp sp o args arrs s).1 = .ok := by
  unfold step runOp at *
  split
  · rfl
  · rename_i hc; rw [hc] at h; exact absurd rfl h

/-- An op that did not complete left the state as it was. -/
theorem step_of_stop (sp : Spec) (o : Op) (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store)
    (h : (runOp sp o args arrs s).1 ≠ .ok) : step sp o args arrs s = s := by
  unfold step runOp at *
  split
  · rename_i hc; rw [hc] at h; exact absurd rfl h
  · rfl

/-- The op's first parameter is named n. -/
def firstParam (o : Op) (n : String) : Bool := o.params.head?.map (·.name) == some n

/-- The op opens with a require of one of the atoms. -/
def opensWith (o : Op) (as : List Atom) : Bool := as.any fun a => decide (a ∈ leadReqs o.body)

def guardedTest (sp : Spec) (t : WriteTest) (as : List Atom) : Bool :=
  sp.ops.all fun o => okB t o.body || opensWith o as

def guardedAnyTest (sp : Spec) (v : Nat) (as : List Atom) : Bool :=
  sp.ops.all fun o => (okB (monoTest v) o.body && okB (antiTest v) o.body) || opensWith o as

theorem opens_of_ok {sp : Spec} {o : Op} {as : List Atom} {args arrs s}
    (hc : opensWith o as = true) (hok : (runOp sp o args arrs s).1 = .ok) : ∃ a ∈ as, AtomAt s args a := by
  obtain ⟨a, ha, hm⟩ := List.any_eq_true.mp hc
  exact ⟨a, ha, runOp_ok_guard sp o args arrs s hok a (by simpa using hm)⟩

/-- An op that lowers a cell of state v, where guardedTest sp (monoTest v)
as holds, completed with one of the atoms true where it started. -/
theorem guarded_lower (sp : Spec) (v : Nat) (as : List Atom) (h : guardedTest sp (monoTest v) as = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step sp o args arrs s).get (v, a, b) < s.get (v, a, b) → ∃ x ∈ as, AtomAt s args x := by
  intro o ho args arrs s a b hlt
  have ht := List.all_eq_true.mp h o ho
  simp only [Bool.or_eq_true] at ht
  rcases ht with ht | ht
  · exact absurd (mono_step sp o v ht args arrs s a b) (Nat.not_le.mpr hlt)
  · refine opens_of_ok ht (runOp_ok_of_ne sp o args arrs s ?_)
    intro he; rw [he] at hlt; exact Nat.lt_irrefl _ hlt

/-- An op that raises a cell of state v, where guardedTest sp (antiTest v)
as holds, completed with one of the atoms true where it started. -/
theorem guarded_raise (sp : Spec) (v : Nat) (as : List Atom) (h : guardedTest sp (antiTest v) as = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      s.get (v, a, b) < (step sp o args arrs s).get (v, a, b) → ∃ x ∈ as, AtomAt s args x := by
  intro o ho args arrs s a b hlt
  have ht := List.all_eq_true.mp h o ho
  simp only [Bool.or_eq_true] at ht
  rcases ht with ht | ht
  · exact absurd (anti_step sp o v ht args arrs s a b) (Nat.not_le.mpr hlt)
  · refine opens_of_ok ht (runOp_ok_of_ne sp o args arrs s ?_)
    intro he; rw [he] at hlt; exact Nat.lt_irrefl _ hlt

/-- An op that changes a cell of state v, where guardedAnyTest sp v as
holds, completed with one of the atoms true where it started. -/
theorem guarded_change (sp : Spec) (v : Nat) (as : List Atom) (h : guardedAnyTest sp v as = true) :
    ∀ o ∈ sp.ops, ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step sp o args arrs s).get (v, a, b) ≠ s.get (v, a, b) → ∃ x ∈ as, AtomAt s args x := by
  intro o ho args arrs s a b hne
  have ht := List.all_eq_true.mp h o ho
  simp only [Bool.or_eq_true, Bool.and_eq_true] at ht
  rcases ht with ⟨h1, h2⟩ | ht
  · exact absurd (Nat.le_antisymm (anti_step sp o v h2 args arrs s a b) (mono_step sp o v h1 args arrs s a b)) hne
  · refine opens_of_ok ht (runOp_ok_of_ne sp o args arrs s ?_)
    intro he; rw [he] at hne; exact hne rfl

/-- sp has an op named n, and every op named n opens with a require of a. -/
def namedTest (sp : Spec) (n : String) (a : Atom) : Bool :=
  sp.ops.any (·.name == n) && sp.ops.all fun o => o.name != n || decide (a ∈ leadReqs o.body)

theorem named_guard (sp : Spec) (n : String) (a : Atom) (h : namedTest sp n a = true) :
    (∃ o ∈ sp.ops, o.name = n) ∧
    ∀ o ∈ sp.ops, o.name = n → ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
      (runOp sp o args arrs s).1 = .ok → AtomAt s args a := by
  simp only [namedTest, Bool.and_eq_true] at h
  refine ⟨?_, fun o ho hn args arrs s hok => ?_⟩
  · obtain ⟨o, ho, hn⟩ := List.any_eq_true.mp h.1
    exact ⟨o, ho, by simpa using hn⟩
  · have := List.all_eq_true.mp h.2 o ho
    simp only [hn, bne_self_eq_false, Bool.false_or, decide_eq_true_eq] at this
    exact runOp_ok_guard sp o args arrs s hok a this

/-- Every op of sp named in ns names its first parameter p. -/
def firstParamTest (sp : Spec) (ns : List String) (p : String) : Bool :=
  sp.ops.all fun o => !(ns.contains o.name) || firstParam o p

theorem first_param (sp : Spec) (ns : List String) (p : String) (h : firstParamTest sp ns p = true) :
    ∀ o ∈ sp.ops, o.name ∈ ns → o.params.head?.map (·.name) = some p := by
  intro o ho hn
  have := List.all_eq_true.mp h o ho
  simp only [firstParam, Bool.or_eq_true, Bool.not_eq_true', beq_iff_eq] at this
  rcases this with h1 | h1
  · simp [hn] at h1
  · exact h1

end Invariants.Tip20

namespace Invariants.Tip20
open Ledger

/-- Every op of sp whose name g maps to an atom names its first parameter
sender and opens with a require of that atom. -/
def gateTest (sp : Spec) (g : String → Option Atom) : Bool :=
  sp.ops.all fun o => match g o.name with
    | some a => firstParam o "sender" && decide (a ∈ leadReqs o.body)
    | none => true

theorem gate_sound (sp : Spec) (g : String → Option Atom) (h : gateTest sp g = true) :
    ∀ o ∈ sp.ops, ∀ a, g o.name = some a → o.params.head?.map (·.name) = some "sender" ∧
      ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store),
        (runOp sp o args arrs s).1 = .ok → AtomAt s args a := by
  intro o ho a hg
  have := List.all_eq_true.mp h o ho
  simp only [hg, Bool.and_eq_true, decide_eq_true_eq] at this
  refine ⟨by simpa [firstParam] using this.1, fun args arrs s hok => runOp_ok_guard sp o args arrs s hok a this.2⟩

/-- Every name of ns is an op of sp. -/
theorem ops_exist (sp : Spec) (ns : List String) (h : ns.all (fun n => sp.ops.any (·.name == n)) = true) :
    ∀ n ∈ ns, ∃ o ∈ sp.ops, o.name = n := by
  intro n hn
  obtain ⟨o, ho, he⟩ := List.any_eq_true.mp (List.all_eq_true.mp h n hn)
  exact ⟨o, ho, by simpa using he⟩

/-- Every op of sp not named in ns writes no cell of state v. -/
def writersTest (sp : Spec) (v : Nat) (ns : List String) : Bool :=
  sp.ops.all fun o => ns.contains o.name || (okB (monoTest v) o.body && okB (antiTest v) o.body)

theorem writers_sound (sp : Spec) (v : Nat) (ns : List String) (h : writersTest sp v ns = true) :
    ∀ o ∈ sp.ops, o.name ∉ ns → ∀ (args : Nat → Nat) (arrs : Nat → List Nat) (s : Store) (a b : Nat),
      (step sp o args arrs s).get (v, a, b) = s.get (v, a, b) := by
  intro o ho hn args arrs s a b
  have := List.all_eq_true.mp h o ho
  simp only [Bool.or_eq_true, Bool.and_eq_true, List.contains_iff_mem] at this
  rcases this with h1 | ⟨h1, h2⟩
  · exact absurd h1 hn
  · exact Nat.le_antisymm (anti_step sp o v h2 args arrs s a b) (mono_step sp o v h1 args arrs s a b)

end Invariants.Tip20

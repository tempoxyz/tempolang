/-
  An axiomatic semantics for tl0's core: total-correctness judgements
  ⟨σ⟩ c ⟨Q⟩ with postconditions indexed by outcome labels, after Schäfer,
  Schneider and Smolka, "Axiomatic Semantics for Compiler Verification"
  (CPP 2016), whose IC indexes postconditions by continuation labels.

  A label (`Out`) is how a piece of code ends: with a value (for an
  expression its word, for a call the function's value, for statements a
  `Flow`: fall through, break, continue or return v) or with a stop (exit c,
  a trap of some kind, ub). A postcondition `Q : Post α` is a predicate on a
  label and the final state. The evaluator's own `.gas` is no label: the
  judgement is about runs that end.

  The judgement `Wp E c σ Q` is an inductive predicate (`WpT`) over `Tree`s,
  the one-step unfoldings of code (`step`): a tree is a result, a jump to
  other code, or code followed by a continuation. Its three rules are the
  paper's: a result satisfies Q; a jump satisfies Q when the code it jumps
  to does; `c; k` satisfies Q when c satisfies an interpolant P whose values
  lead k to Q and whose stops are Q's (the paper's sequencing rule, with the
  stop labels passed through as IC passes continuation labels). The rules
  for each construct (seq, if, while with fuel, call, ...) are theorems
  below, as equivalences (the paper's Theorem 11).

  * `adequacy` (the paper's Theorem 18): ⟨σ⟩ c ⟨Q⟩ ↔ some gas runs c from σ
    to a label and state satisfying Q (and by `run_le` every larger gas).
  * `wpf`: the predicate transformer computed by structural recursion on a
    budget, one unfolding `wpF` per unit (`wpf (g+1) = wpF (wpf g)`); `Wp` is
    a fixed point of the same `wpF` (`wp_fix`) and the union of the `wpf g`
    (`wp_iff_wpf`): the paper's ω-iteration (Fact 39, Lemma 40). tl0 needs
    no general fixed point: loops carry fuel and calls a depth limit.
  * `wp_iInter` (the paper's Theorem 22, for arbitrary nonempty families)
    and `wp_iUnion` (continuity, Lemma 38), from determinism.
-/
import Tl0.Logic

namespace Tl0

/-! Labels and postconditions -/

/-- How a run stops without a value: every `Halt` but the evaluator's gas.
ub's reason is dropped. -/
inductive Stop where
  | exit (c : Word)
  | trap (t : Trap)
  | ub
  deriving Repr, DecidableEq

/-- An outcome label: a value (a `Flow` for statements) or a stop. -/
inductive Out (α : Type) where
  | ok (a : α)
  | stop (x : Stop)

/-- A postcondition: a predicate on the label code ends with and the state. -/
abbrev Post (α : Type) := Out α → State → Prop

/-- A result's label and state; none when it ran out of gas. -/
def R.out {α : Type} : R α → Option (Out α × State)
  | .ok a s => some (.ok a, s)
  | .halt (.exit c) s => some (.stop (.exit c), s)
  | .halt (.trap t) s => some (.stop (.trap t), s)
  | .halt (.ub _) s => some (.stop .ub, s)
  | .halt .gas _ => none

/-- A result satisfies Q: it ended (not out of gas) with a label and state in Q. -/
def Post.lift {α : Type} (Q : Post α) : R α → Prop
  | .ok a s => Q (.ok a) s
  | .halt (.exit c) s => Q (.stop (.exit c)) s
  | .halt (.trap t) s => Q (.stop (.trap t)) s
  | .halt (.ub _) s => Q (.stop .ub) s
  | .halt .gas _ => False

theorem Post.lift_iff_out {α : Type} {Q : Post α} {r : R α} :
    Q.lift r ↔ ∃ o s, r.out = some (o, s) ∧ Q o s := by
  rcases r with ⟨a, s⟩ | ⟨h, s⟩
  · exact ⟨fun hq => ⟨_, _, rfl, hq⟩, fun ⟨o, s', e, hq⟩ => by
      simp only [R.out, Option.some.injEq, Prod.mk.injEq] at e; obtain ⟨rfl, rfl⟩ := e; exact hq⟩
  · cases h <;> first
      | exact ⟨fun hq => ⟨_, _, rfl, hq⟩, fun ⟨o, s', e, hq⟩ => by
          simp only [R.out, Option.some.injEq, Prod.mk.injEq] at e; obtain ⟨rfl, rfl⟩ := e; exact hq⟩
      | exact ⟨False.elim, fun ⟨o, s', e, _⟩ => by simp [R.out] at e⟩

theorem Post.lift_mono {α : Type} {P Q : Post α} {r : R α} (h : ∀ o s, P o s → Q o s) (hp : P.lift r) :
    Q.lift r := by
  rw [Post.lift_iff_out] at hp ⊢
  obtain ⟨o, s, h1, h2⟩ := hp
  exact ⟨o, s, h1, h _ _ h2⟩

theorem Post.lift_congr {α : Type} {P Q : Post α} {r : R α} (h : ∀ o s, P o s ↔ Q o s) :
    P.lift r ↔ Q.lift r :=
  ⟨Post.lift_mono fun o s => (h o s).1, Post.lift_mono fun o s => (h o s).2⟩

/-- Values to K, stops to Q: the postcondition of the first half of `c; k`. -/
def Post.bind {α β : Type} (K : β → State → Prop) (Q : Post α) : Post β
  | .ok b, s => K b s
  | .stop x, s => Q (.stop x) s

theorem Post.lift_bind {α β : Type} {Q : Post α} {r : R β} {f : β → State → R α} :
    Q.lift (r.bind f) ↔ (Post.bind (fun b s => Q.lift (f b s)) Q).lift r := by
  rcases r with ⟨a, s⟩ | ⟨h, s⟩
  · exact Iff.rfl
  · cases h <;> exact Iff.rfl

theorem Post.lift_ext {α : Type} {Q : Post α} {r r' : R α} (h : Q.lift r) (e : r.Ext r') : Q.lift r' := by
  rcases e with rfl | ⟨s, rfl⟩
  · exact h
  · exact h.elim

/-! Code and its one-step unfolding -/

/-- What the evaluator runs: each of its six functions' arguments. -/
inductive Code : Type → Type where
  | expr (e : Expr) : Code Word
  | args (es : List Expr) : Code (List Word)
  | call (f : String) (vs : List Word) : Code Word
  | stmts (ss : List Stmt) : Code Flow
  | stmt (st : Stmt) : Code Flow
  /-- a while loop with k fuel left -/
  | loop (c : Expr) (k : Nat) (body : List Stmt) : Code Flow

/-- The evaluator (Semantics.lean) on code. -/
def Code.run (E : Env) (g : Nat) : {α : Type} → Code α → State → R α
  | _, .expr e, s => evalExpr E g e s
  | _, .args es, s => evalArgs E g es s
  | _, .call f vs, s => callFn E g f vs s
  | _, .stmts ss, s => execStmts E g ss s
  | _, .stmt st, s => execStmt E g st s
  | _, .loop c k b, s => execWhile E g c k b s

/-- Code unfolded one step: a result, a jump to code, or code then a continuation. -/
inductive Tree (α : Type) : Type 1 where
  | done (r : R α)
  | tail (c : Code α) (s : State)
  | bind {β : Type} (c : Code β) (s : State) (k : β → State → Tree α)

def Tree.interp (E : Env) (g : Nat) {α : Type} : Tree α → R α
  | .done r => r
  | .tail c s => Code.run E g c s
  | .bind c s k => (Code.run E g c s).bind fun b s' => (k b s').interp E g

/-- Drop the locals a block declared, keeping the first n (`R.scope`). -/
def State.trim (s : State) (n : Nat) : State := { s with locals := s.locals.drop (s.locals.length - n) }

/-- The state a call's body starts in. -/
def State.enter (s : State) (fn : Fn) (vs : List Word) : State :=
  { s with locals := (fn.params.zip vs).reverse, depth := s.depth + 1 }

/-- The caller's state back after a call. -/
def State.leave (s' s : State) : State := { s' with locals := s.locals, depth := s.depth }

/-- One step of the evaluator, clause by clause as Semantics.lean has it. -/
def step (E : Env) : {α : Type} → Code α → State → Tree α
  | _, .expr e, s =>
    match e with
    | .num v => .done (.ok v s)
    | .var x =>
      .done <|
      match lookupLocal s.locals x with
      | some v => .ok v s
      | none =>
        match E.glob? x with
        | some ⟨a, .scalar .u64⟩ => .ok (s.mem.read64 a) s
        | some ⟨a, .scalar .u8⟩ => .ok (s.mem.read8 a) s
        | _ => .halt (.ub s!"{x}: no local or global scalar") s
    | .index a i =>
      .bind (.expr i) s fun iv s =>
        .done <|
        match E.glob? a with
        | some ⟨b, .array sc n⟩ =>
          if iv.toNat < n then
            match sc with
            | .u64 => .ok (s.mem.read64 (b + 8 * iv.toNat)) s
            | .u8 => .ok (s.mem.read8 (b + iv.toNat)) s
          else .halt (.trap .bounds) s
        | _ => .halt (.ub s!"{a}: no global array") s
    | .bin .land a b =>
      .bind (.expr a) s fun av s =>
        if av = 0 then .done (.ok 0 s) else .bind (.expr b) s fun bv s => .done (.ok (bool (bv != 0)) s)
    | .bin .lor a b =>
      .bind (.expr a) s fun av s =>
        if av ≠ 0 then .done (.ok 1 s) else .bind (.expr b) s fun bv s => .done (.ok (bool (bv != 0)) s)
    | .bin op a b => .bind (.expr a) s fun av s => .bind (.expr b) s fun bv s => .done (binop op av bv s)
    | .lnot a => .bind (.expr a) s fun v s => .done (.ok (bool (v == 0)) s)
    | .call f args => .bind (.args args) s fun vs s => .tail (.call f vs) s
    | .intr i args => .bind (.args args) s fun vs s => .done (intrinsic E i vs s)
    | .write fd buf off len =>
      .bind (.args [fd, off, len]) s fun vs s =>
        .done <|
        match vs, E.glob? buf with
        | [f, o, l], some ⟨b, .array .u8 n⟩ =>
          if o.toNat + l.toNat ≥ 2 ^ 64 ∨ o.toNat + l.toNat > n then .halt (.trap .write) s
          else if f = 1 ∨ f = 2 then
            .ok l { s with events := .write f (s.mem.bytes (b + o.toNat) l.toNat) :: s.events }
          else .halt (.ub "write to an fd other than 1 or 2") s
        | _, _ => .halt (.ub s!"write: {buf} is no global [u8; N]") s
    | .addr a =>
      .done <|
      match E.glob? a with
      | some gi => .ok (BitVec.ofNat 64 gi.addr) s
      | none => .halt (.ub s!"{a}: no global") s
  | _, .args [], s => .done (.ok [] s)
  | _, .args (e :: es), s => .bind (.expr e) s fun v s => .bind (.args es) s fun vs s => .done (.ok (v :: vs) s)
  | _, .call f vs, s =>
    match E.fn? f with
    | none => .done (.halt (.ub s!"{f}: no function") s)
    | some fn =>
      if fn.params.length ≠ vs.length then .done (.halt (.ub s!"{f}: wrong number of arguments") s)
      else if s.depth + 1 > maxDepth then .done (.halt (.trap .depth) s)
      else .bind (.stmts fn.body) (s.enter fn vs) fun fl s' => .done (.ok fl.value (s'.leave s))
  | _, .stmts [], s => .done (.ok .normal s)
  | _, .stmts (st :: rest), s =>
    .bind (.stmt st) s fun fl s =>
      match fl with
      | .normal => .tail (.stmts rest) s
      | fl => .done (.ok fl s)
  | _, .stmt st, s =>
    match st with
    | .decl x e => .bind (.expr e) s fun v s => .done (.ok .normal { s with locals := (x, v) :: s.locals })
    | .assign x e =>
      .bind (.expr e) s fun v s =>
        .done <|
        match setLocal s.locals x v with
        | some ls => .ok .normal { s with locals := ls }
        | none =>
          match E.glob? x with
          | some ⟨a, .scalar .u64⟩ => .ok .normal { s with mem := s.mem.write64 a v }
          | some ⟨a, .scalar .u8⟩ =>
            if v.toNat > 255 then .halt (.trap .u8) s
            else .ok .normal { s with mem := s.mem.set a (v.extractLsb' 0 8) }
          | _ => .halt (.ub s!"{x}: no local or global scalar") s
    | .store a i e =>
      .bind (.expr i) s fun iv s =>
        match E.glob? a with
        | some ⟨b, .array sc n⟩ =>
          if iv.toNat < n then
            .bind (.expr e) s fun v s =>
              .done <|
              match sc with
              | .u64 => .ok .normal { s with mem := s.mem.write64 (b + 8 * iv.toNat) v }
              | .u8 =>
                if v.toNat > 255 then .halt (.trap .u8) s
                else .ok .normal { s with mem := s.mem.set (b + iv.toNat) (v.extractLsb' 0 8) }
          else .done (.halt (.trap .bounds) s)
        | _ => .done (.halt (.ub s!"{a}: no global array") s)
    | .expr e => .bind (.expr e) s fun _ s => .done (.ok .normal s)
    | .ite c t f =>
      .bind (.expr c) s fun cv s =>
        if cv ≠ 0 then .bind (.stmts t) s fun fl s' => .done (.ok fl (s'.trim s.locals.length))
        else .bind (.stmts f) s fun fl s' => .done (.ok fl (s'.trim s.locals.length))
    | .while c n body => .tail (.loop c n body) s
    | .ret none => .done (.ok (.ret 0) s)
    | .ret (some e) => .bind (.expr e) s fun v s => .done (.ok (.ret v) s)
    | .brk => .done (.ok .brk s)
    | .cont => .done (.ok .cont s)
  | _, .loop c k body, s =>
    .bind (.expr c) s fun cv s =>
      if cv = 0 then .done (.ok .normal s)
      else
        match k with
        | 0 => .done (.halt (.trap .fuel) s)
        | k + 1 =>
          .bind (.stmts body) s fun fl s' =>
            match fl with
            | .normal | .cont => .tail (.loop c k body) (s'.trim s.locals.length)
            | .brk => .done (.ok .normal (s'.trim s.locals.length))
            | .ret v => .done (.ok (.ret v) (s'.trim s.locals.length))

/-! The unfolding is the evaluator -/

theorem R.bind_congr {α β : Type} (r : R α) {f f' : α → State → R β} (h : ∀ a s, f a s = f' a s) :
    r.bind f = r.bind f' := by
  cases r <;> simp [R.bind, h]

theorem R.scope_eq (r : R Flow) (n : Nat) : r.scope n = r.bind fun fl s => .ok fl (s.trim n) := by
  cases r <;> rfl

theorem R.leave_eq (r : R Flow) (s0 : State) : r.leave s0 = r.bind fun fl s => .ok fl.value (s.leave s0) := by
  cases r <;> rfl

theorem R.scope_bind {β : Type} (r : R Flow) (n : Nat) (f : Flow → State → R β) :
    (r.scope n).bind f = r.bind fun fl s => f fl (s.trim n) := by
  cases r <;> rfl

theorem run_zero (E : Env) {α : Type} (c : Code α) (s : State) : Code.run E 0 c s = .halt .gas s := by
  cases c <;> simp only [Code.run, evalExpr, evalArgs, callFn, execStmts, execStmt, execWhile]

/-- One unit of gas is one unfolding. -/
theorem run_succ (E : Env) (g : Nat) {α : Type} (c : Code α) (s : State) :
    Code.run E (g + 1) c s = (step E c s).interp E g := by
  cases c with
  | expr e =>
    cases e with
    | bin op a b =>
      cases op
      case land | lor =>
        simp only [Code.run, evalExpr, step, Tree.interp]
        apply R.bind_congr; intro av s'; split <;> rfl
      all_goals rfl
    | _ => rfl
  | args es => cases es <;> rfl
  | call f vs =>
    simp only [Code.run, callFn, step]
    cases E.fn? f with
    | none => rfl
    | some fn =>
      dsimp only
      by_cases h1 : fn.params.length ≠ vs.length
      · rw [ite_eq_left h1, ite_eq_left h1]; rfl
      · rw [ite_eq_right h1, ite_eq_right h1]
        by_cases h2 : s.depth + 1 > maxDepth
        · rw [ite_eq_left h2, ite_eq_left h2]; rfl
        · rw [ite_eq_right h2, ite_eq_right h2]; exact R.leave_eq _ _
  | stmts ss =>
    cases ss with
    | nil => rfl
    | cons st rest =>
      simp only [Code.run, execStmts, step, Tree.interp]
      apply R.bind_congr; intro fl s'; cases fl <;> rfl
  | stmt st =>
    cases st with
    | store a i e =>
      simp only [Code.run, execStmt, step, Tree.interp]
      apply R.bind_congr; intro iv s'
      cases E.glob? a with
      | none => rfl
      | some gi =>
        obtain ⟨b, ty⟩ := gi
        cases ty with
        | scalar sc => rfl
        | agg _ _ => rfl
        | array sc n =>
          dsimp only
          by_cases h : iv.toNat < n
          · rw [ite_eq_left h, ite_eq_left h]; rfl
          · rw [ite_eq_right h, ite_eq_right h]; rfl
    | ite c t f =>
      simp only [Code.run, execStmt, step, Tree.interp]
      apply R.bind_congr; intro cv s'
      split
      · exact R.scope_eq _ _
      · exact R.scope_eq _ _
    | ret e => cases e <;> rfl
    | _ => rfl
  | loop c k b =>
    simp only [Code.run, execWhile, step, Tree.interp]
    apply R.bind_congr; intro cv s'
    split
    · rfl
    · cases k with
      | zero => rfl
      | succ k =>
        simp only [Tree.interp]
        rw [R.scope_bind]
        apply R.bind_congr; intro fl s''
        cases fl <;> rfl

theorem run_ext (E : Env) (g : Nat) {α : Type} (c : Code α) (s : State) :
    (Code.run E g c s).Ext (Code.run E (g + 1) c s) := by
  cases c with
  | expr e => exact (mono E g).1 e s
  | args es => exact (mono E g).2.1 es s
  | call f vs => exact (mono E g).2.2.1 f vs s
  | stmts ss => exact (mono E g).2.2.2.1 ss s
  | stmt st => exact (mono E g).2.2.2.2.1 st s
  | loop c k b => exact (mono E g).2.2.2.2.2 c k b s

/-- More gas extends every run. -/
theorem run_le (E : Env) {g g' : Nat} (h : g ≤ g') {α : Type} (c : Code α) (s : State) :
    (Code.run E g c s).Ext (Code.run E g' c s) := by
  induction h with
  | refl => exact R.Ext.refl _
  | step _ ih => exact R.Ext.trans ih (run_ext E _ c s)

theorem Tree.interp_le (E : Env) {g g' : Nat} (h : g ≤ g') {α : Type} (t : Tree α) :
    (t.interp E g).Ext (t.interp E g') := by
  induction t with
  | done r => exact R.Ext.refl _
  | tail c s => exact run_le E h c s
  | bind c s k ih => exact R.Ext.bind (run_le E h c s) fun b s' => ih b s'

/-- Two runs that both ended agree (determinism). -/
theorem run_agree (E : Env) {α : Type} {c : Code α} {s : State} {g g' : Nat} {P Q : Post α}
    (h : P.lift (Code.run E g c s)) (h' : Q.lift (Code.run E g' c s)) : Code.run E g c s = Code.run E g' c s := by
  rcases Nat.le_total g g' with hg | hg
  · rcases run_le E hg c s with e | ⟨s', e⟩
    · exact e
    · rw [e] at h; exact h.elim
  · rcases run_le E hg c s with e | ⟨s', e⟩
    · exact e.symm
    · rw [e] at h'; exact h'.elim

/-! The judgement -/

/-- ⟨σ⟩ t ⟨Q⟩ for unfolded code: total correctness, every end in Q. -/
inductive WpT (E : Env) : {α : Type} → Tree α → Post α → Prop where
  /-- a result in Q -/
  | done {α : Type} {r : R α} {Q : Post α} : Q.lift r → WpT E (.done r) Q
  /-- a jump: the code it jumps to -/
  | tail {α : Type} {c : Code α} {s : State} {Q : Post α} : WpT E (step E c s) Q → WpT E (.tail c s) Q
  /-- c; k with interpolant P: c ends in P, P's values lead k to Q, P's stops are Q's -/
  | bind {α β : Type} {c : Code β} {s : State} {k : β → State → Tree α} {Q : Post α} (P : Post β) :
      WpT E (step E c s) P →
      (∀ b s', P (.ok b) s' → WpT E (k b s') Q) →
      (∀ x s', P (.stop x) s' → Q (.stop x) s') →
      WpT E (.bind c s k) Q

/-- ⟨σ⟩ c ⟨Q⟩: c run from σ ends, with a label and state in Q. -/
def Wp (E : Env) {α : Type} (c : Code α) (σ : State) (Q : Post α) : Prop := WpT E (step E c σ) Q

/-- Monotonicity in the postcondition (the paper's Fact 10). -/
theorem WpT.mono {E : Env} {α : Type} {t : Tree α} {P Q : Post α} (h : WpT E t P)
    (hPQ : ∀ o s, P o s → Q o s) : WpT E t Q := by
  induction h with
  | done h => exact .done (Post.lift_mono hPQ h)
  | tail _ ih => exact .tail (ih hPQ)
  | bind P' hc _ hs _ ihk =>
    exact .bind P' hc (fun b s' hb => ihk b s' hb hPQ) (fun x s' hx => hPQ _ _ (hs x s' hx))

theorem Wp.mono {E : Env} {α : Type} {c : Code α} {σ : State} {P Q : Post α} (h : Wp E c σ P)
    (hPQ : ∀ o s, P o s → Q o s) : Wp E c σ Q := WpT.mono h hPQ

theorem Wp.congr {E : Env} {α : Type} {c : Code α} {σ : State} {P Q : Post α}
    (h : ∀ o s, P o s ↔ Q o s) : Wp E c σ P ↔ Wp E c σ Q :=
  ⟨fun hp => hp.mono fun o s => (h o s).1, fun hq => hq.mono fun o s => (h o s).2⟩

/-- What a derivation of each tree shape says (inversion). -/
def WpT.Inv (E : Env) {α : Type} : Tree α → Post α → Prop
  | .done r, Q => Q.lift r
  | .tail c s, Q => Wp E c s Q
  | .bind c s k, Q => Wp E c s (Post.bind (fun b s' => WpT E (k b s') Q) Q)

theorem WpT.inv {E : Env} {α : Type} {t : Tree α} {Q : Post α} (h : WpT E t Q) : WpT.Inv E t Q := by
  cases h with
  | done h => exact h
  | tail h => exact h
  | bind P hc hk hs =>
    exact WpT.mono hc fun o s' ho => by
      cases o with
      | ok b => exact hk b s' ho
      | stop x => exact hs x s' ho

theorem WpT.done_iff {E : Env} {α : Type} {r : R α} {Q : Post α} : WpT E (.done r) Q ↔ Q.lift r :=
  ⟨fun h => h.inv, .done⟩

theorem WpT.tail_iff {E : Env} {α : Type} {c : Code α} {s : State} {Q : Post α} :
    WpT E (.tail c s) Q ↔ Wp E c s Q :=
  ⟨fun h => h.inv, .tail⟩

theorem WpT.bind_iff {E : Env} {α β : Type} {c : Code β} {s : State} {k : β → State → Tree α} {Q : Post α} :
    WpT E (.bind c s k) Q ↔ Wp E c s (Post.bind (fun b s' => WpT E (k b s') Q) Q) :=
  ⟨fun h => h.inv, fun h => .bind _ h (fun _ _ hb => hb) (fun _ _ hx => hx)⟩

/-! Adequacy (the paper's Theorem 18) -/

theorem WpT.sound {E : Env} {α : Type} {t : Tree α} {Q : Post α} (h : WpT E t Q) :
    ∃ g, Q.lift (t.interp E g) := by
  induction h with
  | done h => exact ⟨0, h⟩
  | tail _ ih =>
    obtain ⟨g, hg⟩ := ih
    exact ⟨g + 1, by rw [Tree.interp, run_succ]; exact hg⟩
  | @bind α β c s k Q P _ hk hs ihc ihk =>
    obtain ⟨g, hg⟩ := ihc
    rw [← run_succ] at hg
    cases hr : Code.run E (g + 1) c s with
    | ok b s' =>
      rw [hr] at hg
      obtain ⟨g2, hg2⟩ := ihk b s' hg
      refine ⟨max (g + 1) g2, ?_⟩
      rw [Tree.interp, R.Ext.ok_eq (run_le E (Nat.le_max_left _ _) c s) hr, R.bind_ok]
      exact Post.lift_ext hg2 (Tree.interp_le E (Nat.le_max_right _ _) _)
    | halt h s' =>
      rw [hr] at hg
      refine ⟨g + 1, ?_⟩
      rw [Tree.interp, hr, R.bind_halt]
      cases h <;> first | exact hs _ _ hg | exact hg

theorem WpT.complete_tree {E : Env} {g : Nat}
    (ih : ∀ {β : Type} (c : Code β) (s : State) (P : Post β), P.lift (Code.run E g c s) → Wp E c s P) :
    ∀ {α : Type} (t : Tree α) (Q : Post α), Q.lift (t.interp E g) → WpT E t Q := by
  intro α t
  induction t with
  | done r => exact fun Q h => .done h
  | tail c s => exact fun Q h => .tail (ih c s Q h)
  | bind c s k ihk =>
    intro Q h
    rw [Tree.interp, Post.lift_bind] at h
    exact .bind _ (ih c s _ h) (fun b s' hb => ihk b s' Q hb) (fun _ _ hx => hx)

theorem Wp.complete {E : Env} : ∀ (g : Nat) {α : Type} (c : Code α) (s : State) (Q : Post α),
    Q.lift (Code.run E g c s) → Wp E c s Q := by
  intro g
  induction g with
  | zero => intro α c s Q h; rw [run_zero] at h; exact h.elim
  | succ g ih =>
    intro α c s Q h
    rw [run_succ] at h
    exact WpT.complete_tree (fun c s P hp => ih c s P hp) _ Q h

/-- Adequacy: ⟨σ⟩ c ⟨Q⟩ iff some gas runs c from σ to an end in Q. -/
theorem adequacy (E : Env) {α : Type} (c : Code α) (σ : State) (Q : Post α) :
    Wp E c σ Q ↔ ∃ g, Q.lift (Code.run E g c σ) := by
  constructor
  · intro h
    obtain ⟨g, hg⟩ := WpT.sound h
    exact ⟨g + 1, by rw [run_succ]; exact hg⟩
  · rintro ⟨g, hg⟩
    exact Wp.complete g c σ Q hg

/-- Adequacy with the label and state spelled out: the evaluator, given
enough gas, reaches ℓ, τ with Q ℓ τ (and every larger gas does, `out_stable`). -/
theorem adequacy_out (E : Env) {α : Type} (c : Code α) (σ : State) (Q : Post α) :
    Wp E c σ Q ↔ ∃ g ℓ τ, (Code.run E g c σ).out = some (ℓ, τ) ∧ Q ℓ τ := by
  rw [adequacy]
  simp only [Post.lift_iff_out]

/-- Once some gas reaches an end, every larger gas reaches the same one. -/
theorem out_stable (E : Env) {α : Type} {c : Code α} {σ : State} {g g' : Nat} {o : Out α × State}
    (h : (Code.run E g c σ).out = some o) (hg : g ≤ g') : (Code.run E g' c σ).out = some o := by
  rcases run_le E hg c σ with e | ⟨s, e⟩
  · rw [← e]; exact h
  · rw [e] at h; cases h

/-- When some gas runs c to an end, the judgement is that end's. -/
theorem wp_iff_lift (E : Env) {α : Type} {c : Code α} {σ : State} {g : Nat} (Q : Post α)
    (hg : (Code.run E g c σ).out ≠ none) : Wp E c σ Q ↔ Q.lift (Code.run E g c σ) := by
  rw [adequacy]
  constructor
  · rintro ⟨g', h'⟩
    have hl : Post.lift (α := α) (fun _ _ => True) (Code.run E g c σ) := by
      rw [Post.lift_iff_out]
      cases h : (Code.run E g c σ).out with
      | none => exact absurd h hg
      | some p => exact ⟨p.1, p.2, rfl, trivial⟩
    rw [run_agree E hl h']; exact h'
  · intro h; exact ⟨g, h⟩

/-! Determinism: the paper's Theorems 21 and 22 and Lemma 38 -/

/-- The absurd postcondition holds nowhere (Lemma 3). -/
theorem wp_false (E : Env) {α : Type} (c : Code α) (σ : State) : ¬ Wp E c σ (fun _ _ => False) := by
  intro h
  obtain ⟨g, o, s, -, h⟩ := (adequacy_out E c σ _).1 h
  exact h

/-- Every judgement is a singleton one and a fact about its end (Theorem 21). -/
theorem wp_singleton (E : Env) {α : Type} (c : Code α) (σ : State) (Q : Post α) :
    Wp E c σ Q ↔ ∃ ℓ τ, Wp E c σ (fun ℓ' τ' => ℓ' = ℓ ∧ τ' = τ) ∧ Q ℓ τ := by
  constructor
  · intro h
    obtain ⟨g, ℓ, τ, hr, hq⟩ := (adequacy_out E c σ Q).1 h
    exact ⟨ℓ, τ, (adequacy_out E c σ _).2 ⟨g, ℓ, τ, hr, rfl, rfl⟩, hq⟩
  · rintro ⟨ℓ, τ, h, hq⟩
    exact h.mono fun ℓ' τ' ⟨e1, e2⟩ => e1 ▸ e2 ▸ hq

/-- wp distributes over every nonempty intersection (Theorem 22). -/
theorem wp_iInter (E : Env) {α : Type} (c : Code α) (σ : State) {ι : Sort _} [Nonempty ι]
    (Q : ι → Post α) : Wp E c σ (fun ℓ τ => ∀ i, Q i ℓ τ) ↔ ∀ i, Wp E c σ (Q i) := by
  constructor
  · intro h i
    exact h.mono fun ℓ τ hq => hq i
  · intro h
    obtain ⟨i0⟩ := ‹Nonempty ι›
    obtain ⟨g0, ℓ, τ, hr0, -⟩ := (adequacy_out E c σ _).1 (h i0)
    refine (adequacy_out E c σ _).2 ⟨g0, ℓ, τ, hr0, fun i => ?_⟩
    obtain ⟨g, ℓ', τ', hr, hq⟩ := (adequacy_out E c σ _).1 (h i)
    have e := out_stable E hr (Nat.le_max_left g g0)
    rw [out_stable E hr0 (Nat.le_max_right g g0)] at e
    cases e
    exact hq

theorem wp_and (E : Env) {α : Type} (c : Code α) (σ : State) (P Q : Post α) :
    Wp E c σ (fun ℓ τ => P ℓ τ ∧ Q ℓ τ) ↔ Wp E c σ P ∧ Wp E c σ Q := by
  constructor
  · intro h; exact ⟨h.mono fun _ _ x => x.1, h.mono fun _ _ x => x.2⟩
  · rintro ⟨hp, hq⟩
    have h := (wp_iInter E c σ (fun b : Bool => if b then P else Q)).2 fun b => by
      cases b
      · exact hq
      · exact hp
    exact h.mono fun ℓ τ x => ⟨x true, x false⟩

/-- wp distributes over every union (continuity, Lemma 38). -/
theorem wp_iUnion (E : Env) {α : Type} (c : Code α) (σ : State) {ι : Sort _} (Q : ι → Post α) :
    Wp E c σ (fun ℓ τ => ∃ i, Q i ℓ τ) ↔ ∃ i, Wp E c σ (Q i) := by
  constructor
  · intro h
    obtain ⟨g, ℓ, τ, hr, i, hq⟩ := (adequacy_out E c σ _).1 h
    exact ⟨i, (adequacy_out E c σ _).2 ⟨g, ℓ, τ, hr, hq⟩⟩
  · rintro ⟨i, h⟩
    exact h.mono fun ℓ τ hq => ⟨i, hq⟩

/-! The computable predicate transformer: structural equations and ω-iteration -/

/-- A predicate transformer on all code. -/
abbrev PT := ∀ {β : Type}, Code β → State → Post β → Prop

/-- wp of an unfolded tree, given wp of the code it runs. -/
def Tree.wpf {α : Type} (W : PT) : Tree α → Post α → Prop
  | .done r, Q => Q.lift r
  | .tail c s, Q => W c s Q
  | .bind c s k, Q => W c s (Post.bind (fun b s' => (k b s').wpf W Q) Q)

/-- The paper's F: one unfolding of every construct, given wp of the code below it. -/
def wpF (E : Env) (W : PT) {α : Type} (c : Code α) (σ : State) (Q : Post α) : Prop := (step E c σ).wpf W Q

/-- The weakest precondition by structural recursion on a budget:
`wpf (g + 1) = wpF (wpf g)`, the g-th approximation from ⊥. -/
def wpf (E : Env) : Nat → PT
  | 0, _, _, _, _ => False
  | g + 1, _, c, σ, Q => wpF E (fun c σ Q => wpf E g c σ Q) c σ Q

theorem wpf_succ (E : Env) (g : Nat) {α : Type} (c : Code α) (σ : State) (Q : Post α) :
    wpf E (g + 1) c σ Q = wpF E (fun c σ Q => wpf E g c σ Q) c σ Q := rfl

/-- The approximations are the evaluator at that gas. -/
theorem wpf_iff_run (E : Env) : ∀ (g : Nat) {α : Type} (c : Code α) (σ : State) (Q : Post α),
    wpf E g c σ Q ↔ Q.lift (Code.run E g c σ) := by
  intro g
  induction g with
  | zero => intro α c σ Q; rw [run_zero]; exact Iff.rfl
  | succ g ih =>
    intro α c σ Q
    rw [wpf_succ, run_succ, wpF]
    generalize step E c σ = t
    induction t generalizing Q with
    | done r => exact Iff.rfl
    | tail c s => exact ih c s Q
    | bind c s k ihk =>
      rw [Tree.wpf, Tree.interp, Post.lift_bind, ih]
      apply Post.lift_congr
      intro o s'
      cases o with
      | ok b => exact ihk b s' Q
      | stop x => exact Iff.rfl

/-- The judgement is the union of the approximations (the paper's Lemma 40). -/
theorem wp_iff_wpf (E : Env) {α : Type} (c : Code α) (σ : State) (Q : Post α) :
    Wp E c σ Q ↔ ∃ g, wpf E g c σ Q := by
  rw [adequacy]
  simp only [wpf_iff_run]

theorem wpf_mono_gas (E : Env) {g g' : Nat} (h : g ≤ g') {α : Type} {c : Code α} {σ : State} {Q : Post α}
    (hw : wpf E g c σ Q) : wpf E g' c σ Q := by
  rw [wpf_iff_run] at hw ⊢
  exact Post.lift_ext hw (run_le E h c σ)

theorem WpT.iff_wpf {E : Env} {α : Type} (t : Tree α) (Q : Post α) :
    WpT E t Q ↔ t.wpf (fun c σ Q => Wp E c σ Q) Q := by
  induction t generalizing Q with
  | done r => exact WpT.done_iff
  | tail c s => exact WpT.tail_iff
  | bind c s k ihk =>
    rw [WpT.bind_iff, Tree.wpf]
    apply Wp.congr
    intro o s'
    cases o with
    | ok b => exact ihk b s' Q
    | stop x => exact Iff.rfl

/-- The judgement is a fixed point of F. -/
theorem wp_fix (E : Env) {α : Type} (c : Code α) (σ : State) (Q : Post α) :
    Wp E c σ Q ↔ wpF E (fun c σ Q => Wp E c σ Q) c σ Q := WpT.iff_wpf _ _

/-! The structural equations, for every transformer that respects equivalent
postconditions: both `Wp` (by `wp_fix`) and each `wpf g` (by `wpf_succ`). -/

/-- W gives equivalent postconditions equivalent preconditions. -/
def PT.Congr (W : PT) : Prop :=
  ∀ {β : Type} (c : Code β) (σ : State) (P Q : Post β), (∀ ℓ τ, P ℓ τ ↔ Q ℓ τ) → (W c σ P ↔ W c σ Q)

theorem wp_congr (E : Env) : PT.Congr (fun c σ Q => Wp E c σ Q) := fun _ _ _ _ h => Wp.congr h

theorem wpf_congr (E : Env) (g : Nat) : PT.Congr (fun c σ Q => wpf E g c σ Q) := by
  intro β c σ P Q h
  show wpf E g c σ P ↔ wpf E g c σ Q
  rw [wpf_iff_run, wpf_iff_run]
  exact Post.lift_congr h

/-- Fall through to K, every other label to Q: the postcondition of `s` in `s; t`. -/
def Post.seq (K : State → Prop) (Q : Post Flow) : Post Flow :=
  Post.bind (fun fl s => match fl with | .normal => K s | fl => Q (.ok fl) s) Q

/-- Q after a block drops the locals it declared (n kept). -/
def Post.scope (n : Nat) (Q : Post Flow) : Post Flow := Post.bind (fun fl s => Q (.ok fl) (s.trim n)) Q

/-- Q of a call, from its body's label: a return's value, else 0, and the caller's locals and depth. -/
def Post.leave (s0 : State) (Q : Post Word) : Post Flow :=
  Post.bind (fun fl s => Q (.ok fl.value) (s.leave s0)) Q

/-- After a loop body (n locals kept): fall through and continue go to K (the
loop with one less fuel), break ends the loop normally, return passes. -/
def Post.loop (n : Nat) (K : State → Prop) (Q : Post Flow) : Post Flow :=
  Post.bind (fun fl s => match fl with
    | .normal | .cont => K (s.trim n)
    | .brk => Q (.ok .normal) (s.trim n)
    | .ret v => Q (.ok (.ret v)) (s.trim n)) Q

section equations
variable (E : Env) {W : PT} (hW : PT.Congr W)
include hW

omit hW in
theorem F_nil (σ : State) (Q : Post Flow) : wpF E W (.stmts []) σ Q ↔ Q (.ok .normal) σ := Iff.rfl

/-- wp (s; t) Q = wp s Q[normal ↦ wp t Q] -/
theorem F_seq (st : Stmt) (rest : List Stmt) (σ : State) (Q : Post Flow) :
    wpF E W (.stmts (st :: rest)) σ Q ↔ W (.stmt st) σ (Post.seq (fun s => W (.stmts rest) s Q) Q) := by
  apply hW
  intro ℓ τ
  rcases ℓ with fl | x
  · cases fl <;> exact Iff.rfl
  · exact Iff.rfl

/-- wp (if c t f) Q: c's value picks a branch, run in its own scope. -/
theorem F_ite (c : Expr) (t f : List Stmt) (σ : State) (Q : Post Flow) :
    wpF E W (.stmt (.ite c t f)) σ Q ↔
      W (.expr c) σ (Post.bind (fun cv s =>
        if cv ≠ 0 then W (.stmts t) s (Post.scope s.locals.length Q)
        else W (.stmts f) s (Post.scope s.locals.length Q)) Q) := by
  apply hW
  intro ℓ τ
  rcases ℓ with cv | x
  · show Tree.wpf W (if cv ≠ 0 then _ else _) Q ↔ (if cv ≠ 0 then _ else _)
    split
    · exact hW _ _ _ _ fun ℓ τ => by rcases ℓ with _ | _ <;> exact Iff.rfl
    · exact hW _ _ _ _ fun ℓ τ => by rcases ℓ with _ | _ <;> exact Iff.rfl
  · exact Iff.rfl

omit hW in
theorem F_while (c : Expr) (n : Nat) (body : List Stmt) (σ : State) (Q : Post Flow) :
    wpF E W (.stmt (.while c n body)) σ Q ↔ W (.loop c n body) σ Q := Iff.rfl

/-- wp of a loop with k fuel: the condition, then the body and the loop
with k - 1 fuel, or the fuel trap when k is spent. -/
theorem F_loop (c : Expr) (k : Nat) (body : List Stmt) (σ : State) (Q : Post Flow) :
    wpF E W (.loop c k body) σ Q ↔
      W (.expr c) σ (Post.bind (fun cv s =>
        if cv = 0 then Q (.ok .normal) s
        else match k with
          | 0 => Q (.stop (.trap .fuel)) s
          | k + 1 => W (.stmts body) s (Post.loop s.locals.length (fun s' => W (.loop c k body) s' Q) Q)) Q) := by
  apply hW
  intro ℓ τ
  rcases ℓ with cv | x
  · show Tree.wpf W (if cv = 0 then _ else _) Q ↔ (if cv = 0 then _ else _)
    split
    · exact Iff.rfl
    · cases k with
      | zero => exact Iff.rfl
      | succ k =>
        exact hW _ _ _ _ fun ℓ τ => by
          rcases ℓ with fl | x
          · cases fl <;> exact Iff.rfl
          · exact Iff.rfl
  · exact Iff.rfl

/-- wp of a call: the body from the entry state, its end mapped to the caller's. -/
theorem F_call (f : String) (vs : List Word) (σ : State) (Q : Post Word) :
    wpF E W (.call f vs) σ Q ↔
      match E.fn? f with
      | none => Q (.stop .ub) σ
      | some fn =>
        if fn.params.length ≠ vs.length then Q (.stop .ub) σ
        else if σ.depth + 1 > maxDepth then Q (.stop (.trap .depth)) σ
        else W (.stmts fn.body) (σ.enter fn vs) (Post.leave σ Q) := by
  unfold wpF
  simp only [step]
  split
  · exact Iff.rfl
  · split
    · exact Iff.rfl
    · split
      · exact Iff.rfl
      · exact hW _ _ _ _ fun ℓ τ => by rcases ℓ with _ | _ <;> exact Iff.rfl

omit hW in
/-- A call expression: the arguments left to right, then the call. -/
theorem F_callExpr (f : String) (args : List Expr) (σ : State) (Q : Post Word) :
    wpF E W (.expr (.call f args)) σ Q ↔ W (.args args) σ (Post.bind (fun vs s => W (.call f vs) s Q) Q) :=
  Iff.rfl

end equations

/-! The equations for the judgement itself (Theorem 11) -/

theorem wp_nil (E : Env) (σ : State) (Q : Post Flow) : Wp E (.stmts []) σ Q ↔ Q (.ok .normal) σ :=
  (wp_fix E _ σ Q).trans (F_nil E (W := fun c σ Q => Wp E c σ Q) σ Q)

theorem wp_seq (E : Env) (st : Stmt) (rest : List Stmt) (σ : State) (Q : Post Flow) :
    Wp E (.stmts (st :: rest)) σ Q ↔ Wp E (.stmt st) σ (Post.seq (fun s => Wp E (.stmts rest) s Q) Q) :=
  (wp_fix E _ σ Q).trans (F_seq E (wp_congr E) st rest σ Q)

theorem wp_ite (E : Env) (c : Expr) (t f : List Stmt) (σ : State) (Q : Post Flow) :
    Wp E (.stmt (.ite c t f)) σ Q ↔
      Wp E (.expr c) σ (Post.bind (fun cv s =>
        if cv ≠ 0 then Wp E (.stmts t) s (Post.scope s.locals.length Q)
        else Wp E (.stmts f) s (Post.scope s.locals.length Q)) Q) :=
  (wp_fix E _ σ Q).trans (F_ite E (wp_congr E) c t f σ Q)

theorem wp_while (E : Env) (c : Expr) (n : Nat) (body : List Stmt) (σ : State) (Q : Post Flow) :
    Wp E (.stmt (.while c n body)) σ Q ↔ Wp E (.loop c n body) σ Q :=
  (wp_fix E _ σ Q).trans (F_while E (W := fun c σ Q => Wp E c σ Q) c n body σ Q)

theorem wp_loop (E : Env) (c : Expr) (k : Nat) (body : List Stmt) (σ : State) (Q : Post Flow) :
    Wp E (.loop c k body) σ Q ↔
      Wp E (.expr c) σ (Post.bind (fun cv s =>
        if cv = 0 then Q (.ok .normal) s
        else match k with
          | 0 => Q (.stop (.trap .fuel)) s
          | k + 1 => Wp E (.stmts body) s (Post.loop s.locals.length (fun s' => Wp E (.loop c k body) s' Q) Q)) Q) :=
  (wp_fix E _ σ Q).trans (F_loop E (wp_congr E) c k body σ Q)

theorem wp_call (E : Env) (f : String) (vs : List Word) (σ : State) (Q : Post Word) :
    Wp E (.call f vs) σ Q ↔
      match E.fn? f with
      | none => Q (.stop .ub) σ
      | some fn =>
        if fn.params.length ≠ vs.length then Q (.stop .ub) σ
        else if σ.depth + 1 > maxDepth then Q (.stop (.trap .depth)) σ
        else Wp E (.stmts fn.body) (σ.enter fn vs) (Post.leave σ Q) :=
  (wp_fix E _ σ Q).trans (F_call E (wp_congr E) f vs σ Q)

theorem wp_callExpr (E : Env) (f : String) (args : List Expr) (σ : State) (Q : Post Word) :
    Wp E (.expr (.call f args)) σ Q ↔ Wp E (.args args) σ (Post.bind (fun vs s => Wp E (.call f vs) s Q) Q) :=
  (wp_fix E _ σ Q).trans (F_callExpr E (W := fun c σ Q => Wp E c σ Q) f args σ Q)

/-! The same equations for the computable approximations -/

theorem wpf_seq (E : Env) (g : Nat) (st : Stmt) (rest : List Stmt) (σ : State) (Q : Post Flow) :
    wpf E (g + 1) (.stmts (st :: rest)) σ Q ↔
      wpf E g (.stmt st) σ (Post.seq (fun s => wpf E g (.stmts rest) s Q) Q) :=
  F_seq E (wpf_congr E g) st rest σ Q

theorem wpf_ite (E : Env) (g : Nat) (c : Expr) (t f : List Stmt) (σ : State) (Q : Post Flow) :
    wpf E (g + 1) (.stmt (.ite c t f)) σ Q ↔
      wpf E g (.expr c) σ (Post.bind (fun cv s =>
        if cv ≠ 0 then wpf E g (.stmts t) s (Post.scope s.locals.length Q)
        else wpf E g (.stmts f) s (Post.scope s.locals.length Q)) Q) :=
  F_ite E (wpf_congr E g) c t f σ Q

theorem wpf_loop (E : Env) (g : Nat) (c : Expr) (k : Nat) (body : List Stmt) (σ : State) (Q : Post Flow) :
    wpf E (g + 1) (.loop c k body) σ Q ↔
      wpf E g (.expr c) σ (Post.bind (fun cv s =>
        if cv = 0 then Q (.ok .normal) s
        else match k with
          | 0 => Q (.stop (.trap .fuel)) s
          | k + 1 =>
            wpf E g (.stmts body) s (Post.loop s.locals.length (fun s' => wpf E g (.loop c k body) s' Q) Q)) Q) :=
  F_loop E (wpf_congr E g) c k body σ Q

theorem wpf_call (E : Env) (g : Nat) (f : String) (vs : List Word) (σ : State) (Q : Post Word) :
    wpf E (g + 1) (.call f vs) σ Q ↔
      match E.fn? f with
      | none => Q (.stop .ub) σ
      | some fn =>
        if fn.params.length ≠ vs.length then Q (.stop .ub) σ
        else if σ.depth + 1 > maxDepth then Q (.stop (.trap .depth)) σ
        else wpf E g (.stmts fn.body) (σ.enter fn vs) (Post.leave σ Q) :=
  F_call E (wpf_congr E g) f vs σ Q

end Tl0

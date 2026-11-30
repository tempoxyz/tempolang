/-
  Specification preservation as the refinement notion for translation
  validation (Schäfer, Schneider and Smolka, CPP 2016, section 7):

      c ≲ c'  :=  ∀ Q, wp c Q ⊆ wp c' Q

  over the postconditions a contract admits. tl0tv's rule is that ub and
  the traps the caller rules out carry no obligation: a run of the source
  that reaches them asks nothing of the target. So the admissible
  postconditions (`Post.Respects`) are false at ub and at every excluded
  trap (a judgement ⟨σ⟩ c ⟨Q⟩ for such a Q says c avoids them from σ, so
  the target owes Q only where the source is defined), and at a halt they
  read only what a halt leaves observable: memory, events, carry and the
  arena, not the locals or the call depth of the frame it stopped in.

  Proven: ≲ is a preorder (`Refines.refl`, `Refines.trans`), it is the
  paper's Theorem 34 (4) on runs (`refines_iff_runs`), it is compatible with
  tl0's statement contexts (`Refines.seq`, `Refines.ite`, `Refines.loop`,
  `Refines.while`), and per-function obligations compose across calls
  (`link`): when every function of E' refines E's of the same name as
  called, every piece of code refines across the two programs. A worked
  example: constant folding, `Examples.fold_refines`.
-/
import Tl0.WP

namespace Tl0

/-- A contract: the trap kinds the caller rules out (with ub, they carry no obligation). -/
structure Contract where
  excluded : Trap → Prop

/-- Everything but the frame: what a halt leaves observable. -/
def State.forget (s : State) : State := { s with locals := [], depth := 0 }

/-- A postcondition the contract admits: no promise at ub or an excluded
trap, and at a halt only the observable state counts. -/
def Post.Respects {α : Type} (X : Contract) (Q : Post α) : Prop :=
  (∀ s, ¬ Q (.stop .ub) s) ∧ (∀ t s, X.excluded t → ¬ Q (.stop (.trap t)) s) ∧
  (∀ x s, Q (.stop x) s ↔ Q (.stop x) s.forget)

theorem Post.Respects.bind {α β : Type} {X : Contract} {Q : Post α} (h : Q.Respects X) (K : β → State → Prop) :
    (Post.bind K Q).Respects X :=
  ⟨h.1, h.2.1, h.2.2⟩

/-- c in E is refined by c' in E': every admissible specification of c holds of c'. -/
def Refines (X : Contract) (E : Env) {α : Type} (c : Code α) (E' : Env) (c' : Code α) : Prop :=
  ∀ Q : Post α, Q.Respects X → ∀ σ, Wp E c σ Q → Wp E' c' σ Q

theorem Refines.refl (X : Contract) (E : Env) {α : Type} (c : Code α) : Refines X E c E c :=
  fun _ _ _ h => h

theorem Refines.trans {X : Contract} {E E' E'' : Env} {α : Type} {c : Code α} {c' : Code α} {c'' : Code α}
    (h1 : Refines X E c E' c') (h2 : Refines X E' c' E'' c'') : Refines X E c E'' c'' :=
  fun Q hQ σ h => h2 Q hQ σ (h1 Q hQ σ h)

/-! Theorem 34 (2) ⇔ (4): refinement on runs -/

/-- A label the contract leaves defined. -/
def Out.Defined {α : Type} (X : Contract) : Out α → Prop
  | .stop .ub => False
  | .stop (.trap t) => ¬ X.excluded t
  | _ => True

/-- Two final states agree on what the label lets be observed. -/
def Out.Same {α : Type} : Out α → State → State → Prop
  | .ok _, τ, τ' => τ' = τ
  | .stop _, τ, τ' => τ'.forget = τ.forget

/-- c from σ ends with ℓ and τ. -/
def Reaches (E : Env) {α : Type} (c : Code α) (σ : State) (ℓ : Out α) (τ : State) : Prop :=
  Wp E c σ (fun ℓ' τ' => ℓ' = ℓ ∧ τ' = τ)

theorem Out.same_refl {α : Type} (ℓ : Out α) (τ : State) : ℓ.Same τ τ := by
  cases ℓ <;> rfl

theorem State.forget_forget (s : State) : s.forget.forget = s.forget := rfl

/-- Refinement is: every defined end of the source is an end of the target
(up to the frame, at a halt). -/
theorem refines_iff_runs (X : Contract) (E E' : Env) {α : Type} (c c' : Code α) :
    Refines X E c E' c' ↔
      ∀ σ ℓ τ, ℓ.Defined X → Reaches E c σ ℓ τ → ∃ τ', Reaches E' c' σ ℓ τ' ∧ ℓ.Same τ τ' := by
  constructor
  · intro h σ ℓ τ hd hr
    have hQ : Post.Respects X (fun ℓ' τ' => ℓ' = ℓ ∧ ℓ.Same τ τ') := by
      refine ⟨?_, ?_, ?_⟩
      · rintro s ⟨rfl, -⟩; exact hd
      · rintro t s ht ⟨rfl, -⟩; exact hd ht
      · intro x s
        constructor
        · rintro ⟨rfl, hs⟩; exact ⟨rfl, hs⟩
        · rintro ⟨rfl, hs⟩; exact ⟨rfl, hs⟩
    have := h _ hQ σ (hr.mono fun ℓ' τ' h' => by
      obtain ⟨rfl, rfl⟩ := h'
      exact ⟨rfl, Out.same_refl _ _⟩)
    obtain ⟨ℓ', τ', h1, rfl, h2⟩ := (wp_singleton E' c' σ _).1 this
    exact ⟨τ', h1, h2⟩
  · intro h Q hQ σ hw
    obtain ⟨ℓ, τ, hr, hq⟩ := (wp_singleton E c σ Q).1 hw
    have hd : ℓ.Defined X := by
      rcases ℓ with a | (c | t | _)
      · trivial
      · trivial
      · exact fun ht => hQ.2.1 t τ ht hq
      · exact hQ.1 τ hq
    obtain ⟨τ', hr', hs⟩ := h σ ℓ τ hd hr
    refine hr'.mono fun ℓ' τ'' ⟨e1, e2⟩ => ?_
    rw [e1, e2]
    clear hr hr' hd
    rcases ℓ with a | x
    · cases hs; exact hq
    · have hs' : τ'.forget = τ.forget := hs
      exact (hQ.2.2 x τ').2 (by rw [hs']; exact (hQ.2.2 x τ).1 hq)

/-- Theorem 34 (3): refinement is preservation of Hoare triples. -/
theorem refines_iff_triples (X : Contract) (E E' : Env) {α : Type} (c c' : Code α) :
    Refines X E c E' c' ↔
      ∀ (P : State → Prop) (Q : Post α), Q.Respects X → (∀ σ, P σ → Wp E c σ Q) → ∀ σ, P σ → Wp E' c' σ Q :=
  ⟨fun h _ Q hQ hs σ hp => h Q hQ σ (hs σ hp), fun h Q hQ σ hw => h (· = σ) Q hQ (fun _ e => e ▸ hw) σ rfl⟩

/-! Statement contexts -/

section contexts
variable {X : Contract} {E E' : Env}

/-- Statements with the same globals and functions: the contexts below
refine within one program (`link` goes across programs). -/
theorem Refines.seq {st st' : Stmt} {rest rest' : List Stmt}
    (h1 : Refines X E (.stmt st) E (.stmt st')) (h2 : Refines X E (.stmts rest) E (.stmts rest')) :
    Refines X E (.stmts (st :: rest)) E (.stmts (st' :: rest')) := by
  intro Q hQ σ h
  rw [wp_seq] at h ⊢
  have h' := h1 _ (hQ.bind _) σ h
  refine h'.mono fun ℓ τ hl => ?_
  rcases ℓ with fl | x
  · cases fl
    · exact h2 Q hQ τ hl
    all_goals exact hl
  · exact hl

theorem Refines.cons_left {st st' : Stmt} (rest : List Stmt) (h : Refines X E (.stmt st) E (.stmt st')) :
    Refines X E (.stmts (st :: rest)) E (.stmts (st' :: rest)) :=
  Refines.seq h (Refines.refl X E _)

theorem Refines.cons_right (st : Stmt) {rest rest' : List Stmt} (h : Refines X E (.stmts rest) E (.stmts rest')) :
    Refines X E (.stmts (st :: rest)) E (.stmts (st :: rest')) :=
  Refines.seq (Refines.refl X E _) h

theorem Refines.ite (c : Expr) {t t' f f' : List Stmt}
    (ht : Refines X E (.stmts t) E (.stmts t')) (hf : Refines X E (.stmts f) E (.stmts f')) :
    Refines X E (.stmt (.ite c t f)) E (.stmt (.ite c t' f')) := by
  intro Q hQ σ h
  rw [wp_ite] at h ⊢
  refine h.mono fun ℓ τ hl => ?_
  rcases ℓ with cv | x
  · show (if cv ≠ 0 then _ else _)
    have hl' : (if cv ≠ 0 then _ else _) := hl
    split
    · rw [ite_eq_left ‹_›] at hl'; exact ht _ (hQ.bind _) τ hl'
    · rw [ite_eq_right ‹_›] at hl'; exact hf _ (hQ.bind _) τ hl'
  · exact hl

theorem Refines.loop (c : Expr) {body body' : List Stmt} (hb : Refines X E (.stmts body) E (.stmts body')) :
    ∀ k, Refines X E (.loop c k body) E (.loop c k body') := by
  intro k
  induction k with
  | zero =>
    intro Q hQ σ h
    rw [wp_loop] at h ⊢
    exact h
  | succ k ih =>
    intro Q hQ σ h
    rw [wp_loop] at h ⊢
    refine h.mono fun ℓ τ hl => ?_
    rcases ℓ with cv | x
    · show (if cv = 0 then _ else _)
      have hl' : (if cv = 0 then _ else _) := hl
      split
      · rw [ite_eq_left ‹_›] at hl'; exact hl'
      · rw [ite_eq_right ‹_›] at hl'
        refine (hb _ (hQ.bind _) τ hl').mono fun ℓ' τ' hl2 => ?_
        rcases ℓ' with fl | x'
        · cases fl
          · exact ih Q hQ _ hl2
          · exact hl2
          · exact ih Q hQ _ hl2
          · exact hl2
        · exact hl2
    · exact hl

theorem Refines.while (c : Expr) (n : Nat) {body body' : List Stmt} (hb : Refines X E (.stmts body) E (.stmts body')) :
    Refines X E (.stmt (.while c n body)) E (.stmt (.while c n body')) := by
  intro Q hQ σ h
  rw [wp_while] at h ⊢
  exact Refines.loop c hb n Q hQ σ h

end contexts

/-! Calls: per-function obligations compose -/

/-- tl0tv's per-function obligation: fn' (the validated code) refines fn
as called from any caller state with arguments the arity admits, in the
program E' whose callees are already the validated ones. -/
def FnRefines (X : Contract) (E' : Env) (fn fn' : Fn) : Prop :=
  fn'.params.length = fn.params.length ∧
  ∀ (vs : List Word) (σ : State) (Q : Post Word), Q.Respects X → fn.params.length = vs.length →
    σ.depth + 1 ≤ maxDepth →
    Wp E' (.stmts fn.body) (σ.enter fn vs) (Post.leave σ Q) →
    Wp E' (.stmts fn'.body) (σ.enter fn' vs) (Post.leave σ Q)

/-- E' is E with every function replaced by one that refines it. -/
def ProgRefines (X : Contract) (E E' : Env) : Prop :=
  E' = { E with fns := E'.fns } ∧
  ∀ f fn, E.fn? f = some fn → ∃ fn', E'.fn? f = some fn' ∧ FnRefines X E' fn fn'

theorem Post.Respects.leave {X : Contract} {Q : Post Word} (h : Q.Respects X) (s0 : State) :
    (Post.leave s0 Q).Respects X := h.bind _

def Code.isCall {α : Type} : Code α → Bool
  | .call _ _ => true
  | _ => false

/-- Only a call looks at the functions. -/
theorem step_fns {E E' : Env} (h : E' = { E with fns := E'.fns }) {α : Type} (c : Code α) (σ : State)
    (hc : c.isCall = false) : step E' c σ = step E c σ := by
  rw [h]
  cases c with
  | call f vs => cases hc
  | args es => cases es <;> rfl
  | stmts ss => cases ss <;> rfl
  | _ => rfl

theorem link_run {X : Contract} {E E' : Env} (hE : ProgRefines X E E') :
    ∀ (g : Nat) {α : Type} (c : Code α) (σ : State) (Q : Post α), Q.Respects X →
      Q.lift (Code.run E g c σ) → Wp E' c σ Q := by
  intro g
  induction g with
  | zero => intro α c σ Q _ h; rw [run_zero] at h; exact h.elim
  | succ g ih =>
    have tree : ∀ {α : Type} (t : Tree α) (Q : Post α), Q.Respects X → Q.lift (t.interp E g) → WpT E' t Q := by
      intro α t
      induction t with
      | done r => exact fun Q _ h => .done h
      | tail c s => exact fun Q hQ h => .tail (ih c s Q hQ h)
      | bind c s k ihk =>
        intro Q hQ h
        rw [Tree.interp, Post.lift_bind] at h
        exact .bind _ (ih c s _ (hQ.bind _) h) (fun b s' hb => ihk b s' Q hQ hb) (fun _ _ hx => hx)
    intro α c σ Q hQ h
    cases c with
    | call f vs =>
      simp only [Code.run, callFn] at h
      rw [wp_call]
      cases hf : E.fn? f with
      | none => rw [hf] at h; exact (hQ.1 σ h).elim
      | some fn =>
        rw [hf] at h
        obtain ⟨fn', hf', hlen, hobl⟩ := hE.2 f fn hf
        rw [hf']
        dsimp only at h ⊢
        by_cases h1 : fn.params.length ≠ vs.length
        · rw [ite_eq_left h1] at h; exact (hQ.1 σ h).elim
        · rw [ite_eq_right h1] at h
          rw [ite_eq_right (by rw [hlen]; exact h1)]
          by_cases h2 : σ.depth + 1 > maxDepth
          · rw [ite_eq_left h2] at h; rw [ite_eq_left h2]; exact h
          · rw [ite_eq_right h2] at h; rw [ite_eq_right h2]
            rw [R.leave_eq, Post.lift_bind] at h
            have hb := ih (.stmts fn.body) (σ.enter fn vs) (Post.leave σ Q) (hQ.leave σ) h
            exact hobl vs σ Q hQ (Classical.not_not.1 h1) (by omega) hb
    | expr e =>
      rw [run_succ] at h
      have := tree _ Q hQ h
      show WpT E' (step E' _ σ) Q
      rw [step_fns hE.1 _ σ rfl]; exact this
    | args es =>
      rw [run_succ] at h
      have := tree _ Q hQ h
      show WpT E' (step E' _ σ) Q
      rw [step_fns hE.1 _ σ rfl]; exact this
    | stmts ss =>
      rw [run_succ] at h
      have := tree _ Q hQ h
      show WpT E' (step E' _ σ) Q
      rw [step_fns hE.1 _ σ rfl]; exact this
    | stmt st =>
      rw [run_succ] at h
      have := tree _ Q hQ h
      show WpT E' (step E' _ σ) Q
      rw [step_fns hE.1 _ σ rfl]; exact this
    | loop c k b =>
      rw [run_succ] at h
      have := tree _ Q hQ h
      show WpT E' (step E' _ σ) Q
      rw [step_fns hE.1 _ σ rfl]; exact this

/-- Validated functions compose: when each function of E' refines E's as
called (`FnRefines`, the per-function obligation), every piece of code,
main's call included, refines across the programs. -/
theorem link {X : Contract} {E E' : Env} (hE : ProgRefines X E E') {α : Type} (c : Code α) :
    Refines X E c E' c := by
  intro Q hQ σ h
  obtain ⟨g, hg⟩ := (adequacy E c σ Q).1 h
  exact link_run hE g c σ Q hQ hg

/-! A worked example: constant folding -/

namespace Examples

/-- fn f(x) { let y = 2 + 3; return x + y; } -/
def foldSrc : Fn :=
  ⟨"f", ["x"], [.decl "y" (.bin .add (.num 2) (.num 3)), .ret (some (.bin .add (.var "x") (.var "y")))]⟩

/-- fn f(x) { return x + 5; }: the constant folded and the local gone. -/
def foldOpt : Fn := ⟨"f", ["x"], [.ret (some (.bin .add (.var "x") (.num 5)))]⟩

theorem foldSrc_run (E : Env) (σ : State) (v : Word) :
    Code.run E 5 (.stmts foldSrc.body) (σ.enter foldSrc [v]) =
      if v.toNat + 5 < 2 ^ 64 then .ok (.ret (v + 5)) { σ.enter foldSrc [v] with locals := [("y", 5), ("x", v)] }
      else .halt (.trap .add) { σ.enter foldSrc [v] with locals := [("y", 5), ("x", v)] } := by
  by_cases hv : v.toNat + 5 < 2 ^ 64 <;>
    simp [hv, Code.run, foldSrc, execStmts, execStmt, evalExpr, binop, State.enter, lookupLocal]

theorem foldOpt_run (E : Env) (σ : State) (v : Word) :
    Code.run E 5 (.stmts foldOpt.body) (σ.enter foldOpt [v]) =
      if v.toNat + 5 < 2 ^ 64 then .ok (.ret (v + 5)) (σ.enter foldOpt [v])
      else .halt (.trap .add) (σ.enter foldOpt [v]) := by
  by_cases hv : v.toNat + 5 < 2 ^ 64 <;>
    simp [hv, Code.run, foldOpt, execStmts, execStmt, evalExpr, binop, State.enter, lookupLocal]

/-- The folded function refines the source under every contract, in every program. -/
theorem fold_refines (X : Contract) (E' : Env) : FnRefines X E' foldSrc foldOpt := by
  refine ⟨rfl, ?_⟩
  intro vs σ Q hQ hlen _ h
  match vs, hlen with
  | [v], _ =>
    rw [wp_iff_lift E' (c := .stmts foldSrc.body) (σ := σ.enter foldSrc [v]) (g := 5) _
      (by rw [foldSrc_run]; split <;> simp [R.out]), foldSrc_run] at h
    rw [wp_iff_lift E' (c := .stmts foldOpt.body) (σ := σ.enter foldOpt [v]) (g := 5) _
      (by rw [foldOpt_run]; split <;> simp [R.out]), foldOpt_run]
    by_cases hv : v.toNat + 5 < 2 ^ 64
    · rw [ite_eq_left hv] at h ⊢
      exact h
    · rw [ite_eq_right hv] at h ⊢
      -- the trap states differ only in the frame (the dropped local y)
      have h1 := (hQ.2.2 (.trap .add) _).1 h
      exact (hQ.2.2 (.trap .add) (σ.enter foldOpt [v])).2 h1

/-- A program whose one function is foldSrc, against the same program with
foldOpt: every call refines, by `link`. -/
theorem fold_prog (X : Contract) (E : Env) (hE : E.fns = [foldSrc]) :
    ProgRefines X E { E with fns := [foldOpt] } := by
  refine ⟨rfl, ?_⟩
  intro f fn hf
  simp only [Env.fn?, hE, List.find?] at hf
  by_cases h : (foldSrc.name == f) = true
  · rw [h] at hf
    cases hf
    refine ⟨foldOpt, ?_, fold_refines X _⟩
    simp only [Env.fn?, List.find?]
    rw [show (foldOpt.name == f) = true from h]
  · rw [Bool.not_eq_true] at h
    rw [h] at hf
    cases hf

theorem fold_call (X : Contract) (E : Env) (hE : E.fns = [foldSrc]) (args : List Expr) :
    Refines X E (.expr (.call "f" args)) { E with fns := [foldOpt] } (.expr (.call "f" args)) :=
  link (fold_prog X E hE) _

end Examples

end Tl0

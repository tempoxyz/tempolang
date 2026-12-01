/-
  Forward symbolic execution over the wp judgement (Tl0/WP.lean), for proofs
  about straight-line tl0 code with calls, ifs, early returns and fuelled
  loops, such as gen0's op functions.

  pe evaluates an expression without calls or short-circuits (numbers,
  locals, operators, intrinsics, addresses) to its value and state, or none;
  pe_ev says the evaluator agrees (a name that is no local reads a global
  u64 scalar), so such an expression's wp is its
  postcondition at that value. The sx_* rules each consume the first
  statement of a list: pure parts run through pe, a call leaves a wp of the
  call whose postcondition is the rest of the list, which a callee's
  specification discharges with Wp.mono. Each rule rewrites only the head, so
  a proof runs statement by statement and the continuation is never
  simplified before its state is known.
-/
import Tl0.WP
import Tl0.Logic

namespace Gen0
open Tl0

mutual
/-- An expression without calls or && / ||, evaluated: its value and state. -/
def pe (E : Env) : Expr → State → Option (Word × State)
  | .num v, s => some (v, s)
  | .var x, s =>
    match lookupLocal s.locals x with
    | some v => some (v, s)
    | none =>
      match E.glob? x with
      | some gi =>
        match gi.ty with
        | .scalar .u64 => some (s.mem.read64 gi.addr, s)
        | _ => none
      | none => none
  | .bin op a b, s =>
    if op = .land ∨ op = .lor then none
    else
      match pe E a s with
      | some (x, s1) =>
        match pe E b s1 with
        | some (y, s2) =>
          match binop op x y s2 with
          | .ok r s3 => some (r, s3)
          | .halt _ _ => none
        | none => none
      | none => none
  | .intr i args, s =>
    match pes E args s with
    | some (vs, s1) =>
      match intrinsic E i vs s1 with
      | .ok r s2 => some (r, s2)
      | .halt _ _ => none
    | none => none
  | .addr g, s =>
    match E.glob? g with
    | some gi => some (BitVec.ofNat 64 gi.addr, s)
    | none => none
  | _, _ => none
/-- A list of such expressions, left to right. -/
def pes (E : Env) : List Expr → State → Option (List Word × State)
  | [], s => some ([], s)
  | e :: es, s =>
    match pe E e s with
    | some (v, s1) =>
      match pes E es s1 with
      | some (vs, s2) => some (v :: vs, s2)
      | none => none
    | none => none
end

theorem EvE.addr' {E : Env} {g : String} {gi : GInfo} {s : State} (h : E.glob? g = some gi) :
    EvE E (.addr g) s (BitVec.ofNat 64 gi.addr) s := ⟨1, by rw [evalExpr]; simp only [h]⟩

mutual
theorem pe_ev (E : Env) : ∀ (e : Expr) (s : State) (v : Word) (s' : State),
    pe E e s = some (v, s') → EvE E e s v s'
  | .num w, s, v, s', h => by
    simp only [pe, Option.some.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h; exact EvE.num
  | .var x, s, v, s', h => by
    simp only [pe] at h
    split at h
    · rename_i w hw
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h; exact EvE.var hw
    · rename_i hl
      split at h
      · rename_i gi hg
        split at h
        · rename_i hty
          simp only [Option.some.injEq, Prod.mk.injEq] at h
          obtain ⟨rfl, rfl⟩ := h
          obtain ⟨ga, gt⟩ := gi
          simp only at hty
          subst hty
          exact ⟨1, by rw [evalExpr]; simp only [hl, hg]⟩
        · cases h
      · cases h
  | .bin op a b, s, v, s', h => by
    simp only [pe] at h
    split at h
    · cases h
    · rename_i hop
      split at h
      · rename_i x s1 ha
        split at h
        · rename_i y s2 hb
          split at h
          · rename_i r s3 hr
            simp only [Option.some.injEq, Prod.mk.injEq] at h
            obtain ⟨rfl, rfl⟩ := h
            exact EvE.bin (fun e => hop (Or.inl e)) (fun e => hop (Or.inr e)) (pe_ev E a s x s1 ha)
              (pe_ev E b s1 y s2 hb) hr
          · cases h
        · cases h
      · cases h
  | .intr i args, s, v, s', h => by
    simp only [pe] at h
    split at h
    · rename_i vs s1 ha
      split at h
      · rename_i r s2 hr
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        exact EvE.intr (pes_ev E args s vs s1 ha) hr
      · cases h
    · cases h
  | .addr g, s, v, s', h => by
    simp only [pe] at h
    split at h
    · rename_i gi hg
      simp only [Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h; exact EvE.addr' hg
    · cases h
  | .index _ _, _, _, _, h => by simp [pe] at h
  | .lnot _, _, _, _, h => by simp [pe] at h
  | .call _ _, _, _, _, h => by simp [pe] at h
  | .write _ _ _ _, _, _, _, h => by simp [pe] at h
theorem pes_ev (E : Env) : ∀ (es : List Expr) (s : State) (vs : List Word) (s' : State),
    pes E es s = some (vs, s') → EvA E es s vs s'
  | [], s, vs, s', h => by
    simp only [pes, Option.some.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h; exact EvA.nil
  | e :: es, s, vs, s', h => by
    simp only [pes] at h
    split at h
    · rename_i v s1 he
      split at h
      · rename_i ws s2 hes
        simp only [Option.some.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        exact EvA.cons (pe_ev E e s v s1 he) (pes_ev E es s1 ws s2 hes)
      · cases h
    · cases h
end

theorem wp_expr_pe {E : Env} {e : Expr} {s s' : State} {v : Word} (h : pe E e s = some (v, s')) (Q : Post Word) :
    Wp E (.expr e) s Q ↔ Q (.ok v) s' := by
  obtain ⟨g, hg⟩ := pe_ev E e s v s' h
  have : (Code.run E g (.expr e) s) = .ok v s' := hg
  rw [wp_iff_lift E (g := g) Q (by rw [this]; simp [R.out]), this]
  rfl

theorem wp_args_pes {E : Env} {es : List Expr} {s s' : State} {vs : List Word} (h : pes E es s = some (vs, s'))
    (Q : Post (List Word)) : Wp E (.args es) s Q ↔ Q (.ok vs) s' := by
  obtain ⟨g, hg⟩ := pes_ev E es s vs s' h
  have : (Code.run E g (.args es) s) = .ok vs s' := hg
  rw [wp_iff_lift E (g := g) Q (by rw [this]; simp [R.out]), this]
  rfl

/-! Statement rules: each consumes the head of the list. -/

section rules
variable {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow}

theorem wp_stmt_unfold (st : Stmt) (Q : Post Flow) : Wp E (.stmt st) σ Q ↔ WpT E (step E (.stmt st) σ) Q := Iff.rfl

theorem sx_nil (h : Q (.ok .normal) σ) : Wp E (.stmts []) σ Q := (wp_nil E σ Q).2 h

theorem sx_decl {x : String} {e : Expr} {v : Word} {σ1 : State} (he : pe E e σ = some (v, σ1))
    (h : Wp E (.stmts rest) { σ1 with locals := (x, v) :: σ1.locals } Q) : Wp E (.stmts (.decl x e :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe he]
  simp only [Post.bind, WpT.done_iff, Post.lift, Post.seq]
  exact h

theorem sx_decl_call {x f : String} {args : List Expr} {vs : List Word} {σ1 : State}
    (ha : pes E args σ = some (vs, σ1))
    (h : Wp E (.call f vs) σ1 (Post.bind (fun v s => Wp E (.stmts rest) { s with locals := (x, v) :: s.locals } Q)
      Q)) : Wp E (.stmts (.decl x (.call f args) :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_callExpr, wp_args_pes ha]
  simp only [Post.bind]
  refine h.mono fun o s ho => ?_
  cases o <;> simp_all [Post.bind, WpT.done_iff, Post.lift, Post.seq]

theorem sx_assign {x : String} {e : Expr} {v : Word} {σ1 : State} {ls : List (String × Word)}
    (he : pe E e σ = some (v, σ1)) (hl : setLocal σ1.locals x v = some ls)
    (h : Wp E (.stmts rest) { σ1 with locals := ls } Q) : Wp E (.stmts (.assign x e :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe he]
  simp only [Post.bind, WpT.done_iff, hl, Post.lift, Post.seq]
  exact h

theorem sx_expr {e : Expr} {v : Word} {σ1 : State} (he : pe E e σ = some (v, σ1))
    (h : Wp E (.stmts rest) σ1 Q) : Wp E (.stmts (.expr e :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe he]
  simp only [Post.bind, WpT.done_iff, Post.lift, Post.seq]
  exact h

theorem sx_expr_call {f : String} {args : List Expr} {vs : List Word} {σ1 : State}
    (ha : pes E args σ = some (vs, σ1))
    (h : Wp E (.call f vs) σ1 (Post.bind (fun _ s => Wp E (.stmts rest) s Q) Q)) :
    Wp E (.stmts (.expr (.call f args) :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_callExpr, wp_args_pes ha]
  simp only [Post.bind]
  refine h.mono fun o s ho => ?_
  cases o <;> simp_all [Post.bind, WpT.done_iff, Post.lift, Post.seq]

theorem sx_ite {c : Expr} {t f : List Stmt} {cv : Word} {σ1 : State} (hc : pe E c σ = some (cv, σ1))
    (h : if cv ≠ 0 then Wp E (.stmts t) σ1 (Post.scope σ1.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
      else Wp E (.stmts f) σ1 (Post.scope σ1.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) :
    Wp E (.stmts (.ite c t f :: rest)) σ Q := by
  rw [wp_seq, wp_ite, wp_expr_pe hc]
  exact h

theorem wp_expr_unfold (e : Expr) (P : Post Word) : Wp E (.expr e) σ P ↔ WpT E (step E (.expr e) σ) P := Iff.rfl

/-- op (f(args), k) for a comparison op: the call, then the comparison. -/
theorem wp_cmp_call {op : BinOp} {g : String} {args : List Expr} {k : Word} {vs : List Word} {σ1 : State}
    {P : Post Word} (hop : op = .eq ∨ op = .ne) (ha : pes E args σ = some (vs, σ1))
    (h : Wp E (.call g vs) σ1 (Post.bind (fun va s => P (.ok (if op = .eq then bool (va == k) else bool (va != k))) s) P)) :
    Wp E (.expr (.bin op (.call g args) (.num k))) σ P := by
  have hl : op ≠ .land := by rcases hop with rfl | rfl <;> decide
  have hr : op ≠ .lor := by rcases hop with rfl | rfl <;> decide
  rw [wp_expr_unfold]
  have e1 : step E (.expr (.bin op (.call g args) (.num k))) σ =
      .bind (.expr (.call g args)) σ fun av s => .bind (.expr (.num k)) s fun bv s => .done (binop op av bv s) := by
    rcases hop with rfl | rfl <;> rfl
  rw [e1, WpT.bind_iff, wp_callExpr, wp_args_pes ha]
  simp only [Post.bind]
  refine h.mono fun o s ho => ?_
  cases o with
  | ok va =>
    simp only [Post.bind] at ho ⊢
    rw [WpT.bind_iff, wp_expr_unfold]
    simp only [step, WpT.done_iff, Post.lift, Post.bind]
    rcases hop with rfl | rfl <;> simpa [binop] using ho
  | stop x => exact ho

/-- if f(args) == k { t } else { e } (and != k). -/
theorem sx_ite_call {op : BinOp} {g : String} {args : List Expr} {k : Word} {t f : List Stmt} {vs : List Word}
    {σ1 : State} (hop : op = .eq ∨ op = .ne) (ha : pes E args σ = some (vs, σ1))
    (h : Wp E (.call g vs) σ1 (Post.bind (fun va s =>
      if (if op = .eq then va = k else va ≠ k) then
        Wp E (.stmts t) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
      else Wp E (.stmts f) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) Q)) :
    Wp E (.stmts (.ite (.bin op (.call g args) (.num k)) t f :: rest)) σ Q := by
  rw [wp_seq, wp_ite]
  refine wp_cmp_call hop ha (h.mono fun o s ho => ?_)
  cases o with
  | ok va =>
    simp only [Post.bind] at ho ⊢
    rcases hop with rfl | rfl
    · by_cases e : va = k <;> simp_all [Tl0.bool]
    · by_cases e : va = k <;> simp_all [Tl0.bool]
  | stop x => exact ho

theorem sx_ret {e : Expr} {v : Word} {σ1 : State} (he : pe E e σ = some (v, σ1)) (h : Q (.ok (.ret v)) σ1) :
    Wp E (.stmts (.ret (some e) :: rest)) σ Q := by
  rw [wp_seq, wp_stmt_unfold]
  simp only [step, WpT.bind_iff]
  rw [wp_expr_pe he]
  simp only [Post.bind, WpT.done_iff, Post.lift, Post.seq]
  exact h

/-- while c fuel n { body }; rest. -/
theorem sx_while {c : Expr} {n : Nat} {body : List Stmt} {cv : Word} {σ1 : State} (hc : pe E c σ = some (cv, σ1))
    (h : if cv = 0 then Wp E (.stmts rest) σ1 Q
      else match n with
        | 0 => Q (.stop (.trap .fuel)) σ1
        | k + 1 => Wp E (.stmts body) σ1 (Post.loop σ1.locals.length
            (fun s' => Wp E (.stmts (.while c k body :: rest)) s' Q) (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) :
    Wp E (.stmts (.while c n body :: rest)) σ Q := by
  rw [wp_seq, wp_while, wp_loop, wp_expr_pe hc]
  simp only [Post.bind]
  split
  · rename_i hcv
    simp only [hcv, ite_true] at h
    exact h
  · rename_i hcv
    simp only [hcv, ite_false] at h
    cases n with
    | zero => exact h
    | succ k =>
      refine h.mono fun o s ho => ?_
      simp only [Post.loop, Post.bind] at ho ⊢
      cases o with
      | ok fl =>
        cases fl <;> simp only at ho ⊢ <;> first | exact ho | (rw [wp_seq, wp_while] at ho; exact ho)
      | stop x => exact ho

theorem sx_call {f : String} {fn : Fn} {vs : List Word} {P : Post Word}
    (hf : E.fn? f = some fn) (hn : fn.params.length = vs.length) (hd : σ.depth + 1 ≤ maxDepth)
    (h : Wp E (.stmts fn.body) (σ.enter fn vs) (Post.leave σ P)) : Wp E (.call f vs) σ P := by
  rw [wp_call, hf]
  simp only [hn, ne_eq, not_true_eq_false, ite_false, show ¬ σ.depth + 1 > maxDepth by omega]
  exact h


/-! The same rules with the pure part left to compute: the premise matches
on pe's result, which simp then evaluates, so no rule needs its values
up front. -/

theorem sx_decl' {x : String} {e : Expr}
    (h : match pe E e σ with
      | some (v, σ1) => Wp E (.stmts rest) { σ1 with locals := (x, v) :: σ1.locals } Q
      | none => False) : Wp E (.stmts (.decl x e :: rest)) σ Q := by
  split at h
  · exact sx_decl (by assumption) h
  · exact h.elim

theorem sx_decl_call' {x f : String} {args : List Expr}
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call f vs) σ1
          (Post.bind (fun v s => Wp E (.stmts rest) { s with locals := (x, v) :: s.locals } Q) Q)
      | none => False) : Wp E (.stmts (.decl x (.call f args) :: rest)) σ Q := by
  split at h
  · exact sx_decl_call (by assumption) h
  · exact h.elim

theorem sx_assign' {x : String} {e : Expr}
    (h : match pe E e σ with
      | some (v, σ1) =>
        match setLocal σ1.locals x v with
        | some ls => Wp E (.stmts rest) { σ1 with locals := ls } Q
        | none => False
      | none => False) : Wp E (.stmts (.assign x e :: rest)) σ Q := by
  split at h
  · split at h
    · exact sx_assign (by assumption) (by assumption) h
    · exact h.elim
  · exact h.elim

theorem sx_expr' {e : Expr}
    (h : match pe E e σ with
      | some (_, σ1) => Wp E (.stmts rest) σ1 Q
      | none => False) : Wp E (.stmts (.expr e :: rest)) σ Q := by
  split at h
  · exact sx_expr (by assumption) h
  · exact h.elim

theorem sx_expr_call' {f : String} {args : List Expr}
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call f vs) σ1 (Post.bind (fun _ s => Wp E (.stmts rest) s Q) Q)
      | none => False) : Wp E (.stmts (.expr (.call f args) :: rest)) σ Q := by
  split at h
  · exact sx_expr_call (by assumption) h
  · exact h.elim

theorem sx_ite' {c : Expr} {t f : List Stmt}
    (h : match pe E c σ with
      | some (cv, σ1) =>
        if cv ≠ 0 then Wp E (.stmts t) σ1 (Post.scope σ1.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
        else Wp E (.stmts f) σ1 (Post.scope σ1.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
      | none => False) : Wp E (.stmts (.ite c t f :: rest)) σ Q := by
  split at h
  · exact sx_ite (by assumption) h
  · exact h.elim

theorem sx_ite_call' {op : BinOp} {g : String} {args : List Expr} {k : Word} {t f : List Stmt}
    (hop : op = .eq ∨ op = .ne)
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call g vs) σ1 (Post.bind (fun va s =>
          if (if op = .eq then va = k else va ≠ k) then
            Wp E (.stmts t) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
          else Wp E (.stmts f) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) Q)
      | none => False) :
    Wp E (.stmts (.ite (.bin op (.call g args) (.num k)) t f :: rest)) σ Q := by
  split at h
  · exact sx_ite_call hop (by assumption) h
  · exact h.elim

theorem sx_ret' {e : Expr}
    (h : match pe E e σ with
      | some (v, σ1) => Q (.ok (.ret v)) σ1
      | none => False) : Wp E (.stmts (.ret (some e) :: rest)) σ Q := by
  split at h
  · exact sx_ret (by assumption) h
  · exact h.elim

theorem sx_while' {c : Expr} {n : Nat} {body : List Stmt}
    (h : match pe E c σ with
      | some (cv, σ1) =>
        if cv = 0 then Wp E (.stmts rest) σ1 Q
        else match n with
          | 0 => Q (.stop (.trap .fuel)) σ1
          | k + 1 => Wp E (.stmts body) σ1 (Post.loop σ1.locals.length
              (fun s' => Wp E (.stmts (.while c k body :: rest)) s' Q) (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
      | none => False) : Wp E (.stmts (.while c n body :: rest)) σ Q := by
  split at h
  · exact sx_while (by assumption) h
  · exact h.elim

end rules

/-! The postconditions at a value: rewrite rules that fire only where a
label is applied, never inside a continuation. -/
@[simp] theorem Post.bind_ok' {α β : Type} (K : β → State → Prop) (Q : Post α) (b : β) (s : State) :
    Post.bind K Q (.ok b) s = K b s := rfl
@[simp] theorem Post.bind_stop' {α β : Type} (K : β → State → Prop) (Q : Post α) (x : Stop) (s : State) :
    Post.bind K Q (.stop x) s = Q (.stop x) s := rfl
@[simp] theorem Post.seq_normal (K : State → Prop) (Q : Post Flow) (s : State) :
    Post.seq K Q (.ok .normal) s = K s := rfl
@[simp] theorem Post.seq_ret (K : State → Prop) (Q : Post Flow) (v : Word) (s : State) :
    Post.seq K Q (.ok (.ret v)) s = Q (.ok (.ret v)) s := rfl
@[simp] theorem Post.seq_brk (K : State → Prop) (Q : Post Flow) (s : State) :
    Post.seq K Q (.ok .brk) s = Q (.ok .brk) s := rfl
@[simp] theorem Post.seq_cont (K : State → Prop) (Q : Post Flow) (s : State) :
    Post.seq K Q (.ok .cont) s = Q (.ok .cont) s := rfl
@[simp] theorem Post.seq_stop (K : State → Prop) (Q : Post Flow) (x : Stop) (s : State) :
    Post.seq K Q (.stop x) s = Q (.stop x) s := rfl
@[simp] theorem Post.scope_ok (n : Nat) (Q : Post Flow) (fl : Flow) (s : State) :
    Post.scope n Q (.ok fl) s = Q (.ok fl) (s.trim n) := rfl
@[simp] theorem Post.scope_stop (n : Nat) (Q : Post Flow) (x : Stop) (s : State) :
    Post.scope n Q (.stop x) s = Q (.stop x) s := rfl
@[simp] theorem Post.leave_ok (s0 : State) (Q : Post Word) (fl : Flow) (s : State) :
    Post.leave s0 Q (.ok fl) s = Q (.ok fl.value) (s.leave s0) := rfl
@[simp] theorem Post.loop_normal (n : Nat) (K : State → Prop) (Q : Post Flow) (s : State) :
    Post.loop n K Q (.ok .normal) s = K (s.trim n) := rfl
@[simp] theorem Post.loop_cont (n : Nat) (K : State → Prop) (Q : Post Flow) (s : State) :
    Post.loop n K Q (.ok .cont) s = K (s.trim n) := rfl
@[simp] theorem Post.loop_brk (n : Nat) (K : State → Prop) (Q : Post Flow) (s : State) :
    Post.loop n K Q (.ok .brk) s = Q (.ok .normal) (s.trim n) := rfl
@[simp] theorem Post.loop_ret (n : Nat) (K : State → Prop) (Q : Post Flow) (v : Word) (s : State) :
    Post.loop n K Q (.ok (.ret v)) s = Q (.ok (.ret v)) (s.trim n) := rfl

end Gen0

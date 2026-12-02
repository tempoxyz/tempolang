/-
  w_sub(d, a, b): the 256-bit difference of the words at a and b, mod 2^256,
  written to d, proved from source. Each local is a fresh variable bound by an
  equation right after its statement, so the locals stay atoms.
-/
import Glue.Arith

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0

section rules
variable {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow}

/-- let x = e; rest, with x's value a fresh variable y and y = e's value. -/
theorem sx_decl_g {x : String} {e : Expr}
    (h : match pe E e σ with
      | some (v, σ1) => ∀ y, y = v → Wp E (.stmts rest) { σ1 with locals := (x, y) :: σ1.locals } Q
      | none => False) : Wp E (.stmts (.decl x e :: rest)) σ Q := by
  split at h
  · exact sx_decl (by assumption) (h _ rfl)
  · exact h.elim

/-- x = e; rest, with the new value a fresh variable y and y = e's value. -/
theorem sx_assign_g {x : String} {e : Expr}
    (h : match pe E e σ with
      | some (v, σ1) => ∀ y, y = v →
        match setLocal σ1.locals x y with
        | some ls => Wp E (.stmts rest) { σ1 with locals := ls } Q
        | none => False
      | none => False) : Wp E (.stmts (.assign x e :: rest)) σ Q := by
  split at h
  · rename_i v σ1 he
    have h' := h v rfl
    split at h'
    · exact sx_assign he (by assumption) h'
    · exact h'.elim
  · exact h.elim

end rules

/-- The pure evaluation of a head statement over atom-valued locals. -/
syntax "gz_red" : tactic
macro_rules
  | `(tactic| gz_red) => `(tactic|
    simp only [reduceCtorEq, pe, pes, lookupLocal, setLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false,
      reduceIte, Option.map, binop_lt', intr_wsub', binop_bor', bool_or, Option.map_eq_map,
      Functor.map, Option.some.injEq])

/-- One limb of the borrow chain: x - y - c, with c the borrow in and bo the borrow out. -/
theorem sub_limb (x y cw : Word) (hc : cw.toNat ≤ 1) :
    ((x - y) - cw).toNat + y.toNat + cw.toNat =
      x.toNat + 2 ^ 64 * (Tl0.bool (decide (x.toNat < y.toNat) || decide ((x - y).toNat < cw.toNat))).toNat := by
  have hx := x.isLt; have hy := y.isLt
  rw [toNat_bool']
  simp only [BitVec.toNat_sub]
  by_cases h1 : x.toNat < y.toNat <;> by_cases h2 : (2 ^ 64 - y.toNat + x.toNat) % 2 ^ 64 < cw.toNat <;>
    simp only [h1, h2, decide_true, decide_false, Bool.true_or, Bool.false_or, ite_true, ite_false, Bool.false_eq_true, ] <;> omega

/-- The limbs' difference is the words' difference mod 2^256. -/
theorem sub_words (a0 a1 a2 a3 b0 b1 b2 b3 : Word) :
    let w0 := Tl0.bool (decide (a0.toNat < b0.toNat))
    let w1 := Tl0.bool (decide (a1.toNat < b1.toNat) || decide ((a1 - b1).toNat < w0.toNat))
    let w2 := Tl0.bool (decide (a2.toNat < b2.toNat) || decide ((a2 - b2).toNat < w1.toNat))
    (a0 - b0).toNat + 2 ^ 64 * ((a1 - b1) - w0).toNat + 2 ^ 128 * ((a2 - b2) - w1).toNat +
        2 ^ 192 * ((a3 - b3) - w2).toNat =
      (a0.toNat + 2 ^ 64 * a1.toNat + 2 ^ 128 * a2.toNat + 2 ^ 192 * a3.toNat + 2 ^ 256 -
        (b0.toNat + 2 ^ 64 * b1.toNat + 2 ^ 128 * b2.toNat + 2 ^ 192 * b3.toNat)) % 2 ^ 256 := by
  intro w0 w1 w2
  have e0 : (a0 - b0).toNat + b0.toNat = a0.toNat + 2 ^ 64 * w0.toNat := by
    have := a0.isLt; have := b0.isLt
    simp only [w0, toNat_bool', BitVec.toNat_sub]
    by_cases h1 : a0.toNat < b0.toNat <;> simp only [h1, decide_true, decide_false, ite_true, ite_false, Bool.false_eq_true, ] <;> omega
  have c0 : w0.toNat ≤ 1 := toNat_bool_le _
  have e1 : ((a1 - b1) - w0).toNat + b1.toNat + w0.toNat = a1.toNat + 2 ^ 64 * w1.toNat := sub_limb a1 b1 w0 c0
  have c1 : w1.toNat ≤ 1 := toNat_bool_le _
  have e2 : ((a2 - b2) - w1).toNat + b2.toNat + w1.toNat = a2.toNat + 2 ^ 64 * w2.toNat := sub_limb a2 b2 w1 c1
  have c2 : w2.toNat ≤ 1 := toNat_bool_le _
  have e3 : ((a3 - b3) - w2).toNat = (a3.toNat + 2 ^ 64 * 2 - b3.toNat - w2.toNat) % 2 ^ 64 := by
    have := a3.isLt; have := b3.isLt
    simp only [BitVec.toNat_sub]; omega
  have := a0.isLt; have := a1.isLt; have := a2.isLt; have := a3.isLt
  have := b0.isLt; have := b1.isLt; have := b2.isLt; have := b3.isLt
  have := ((a1 - b1) - w0).isLt; have := ((a2 - b2) - w1).isLt; have := (a0 - b0).isLt
  clear_value w0 w1 w2
  omega

set_option maxHeartbeats 4000000 in
/-- w_sub(d, a, b): the word at a minus the word at b, mod 2^256, written to d; nothing else changes. -/
theorem sub_spec {E : Env} (C : Cx E) (s : State) (d a b : Word) (hd : InData E d.toNat 32)
    (ha : InData E a.toNat 32) (hb : InData E b.toNat 32) (hdep : s.depth + 4 ≤ maxDepth) :
    Wp E (.call "w_sub" [d, a, b]) s (fun o τ => o = .ok 0 ∧ ∃ m, τ = { s with mem := m } ∧
      W m d.toNat = (W s.mem a.toNat + 2 ^ 256 - W s.mem b.toNat) % 2 ^ 256 ∧
      ∀ x, (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = s.mem x) := by
  have hd' := hd
  obtain ⟨hd1, hd2, hd3⟩ := hd
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hb1, hb2, hb3⟩ := hb
  apply sx_call C.sub rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_sub]
  gx_step
  apply sx_call C.subs rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_sub_s]
  apply sx_decl_g; gx_red; intro a0 ea0
  apply sx_decl_g; gx_red; intro a1 ea1
  apply sx_decl_g; gx_red; intro a2 ea2
  apply sx_decl_g; gx_red; intro a3 ea3
  apply sx_decl_g; gx_red; intro b0 eb0
  apply sx_decl_g; gx_red; intro b1 eb1
  apply sx_decl_g; gx_red; intro b2 eb2
  apply sx_decl_g; gx_red; intro b3 eb3
  apply sx_decl_g; gz_red; intro r0 er0
  apply sx_decl_g; gz_red; intro w0 ew0
  apply sx_decl_g; gz_red; intro s1 es1
  apply sx_decl_g; gz_red; intro w1 ew1
  apply sx_decl_g; gz_red; intro r1 er1
  apply sx_assign_g; gz_red; intro w1' ew1'
  apply sx_decl_g; gz_red; intro s2 es2
  apply sx_decl_g; gz_red; intro w2 ew2
  apply sx_decl_g; gz_red; intro r2 er2
  apply sx_assign_g; gz_red; intro w2' ew2'
  apply sx_decl_g; gz_red; intro s3 es3
  apply sx_decl_g; gz_red; intro r3 er3
  apply sx_ret_call'; gz_red
  refine (store4_spec C _ d r0 r1 r2 r3 hd' (by dsimp only; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  gx_red
  refine ⟨_, rfl, ?_, fun x hx => write4_far _ _ _ _ _ _ x hx⟩
  rw [write4_W]
  subst er0 er1 er2 er3 es1 es2 es3 ew1' ew2' ew0 ew1 ew2
  simp only [bool_or]
  subst ea0 ea1 ea2 ea3 eb0 eb1 eb2 eb3
  exact sub_words _ _ _ _ _ _ _ _

end Glue

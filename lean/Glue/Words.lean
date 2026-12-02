/-
  The workspace and the functions np_t20_consume runs, as the parser reads
  them (Glue/Ast.lean), in an environment E (Cx), and what each pure helper
  computes, proved from its source over tl0's wp semantics: np_tw and np_tb
  (scratch word addresses), w_store4, and w_from_be's 32-byte path
  (w_load_be32), for every argument meeting the functions' spans.
-/
import Glue.Ast
import Glue.Bytes
import Gen0.Call
import Gen0.Loop

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0

/-- The node's TIP-20 scratch workspace and the functions of the extract, in E. -/
structure Cx (E : Env) where
  wI : GInfo
  wG : E.glob? "np_w_buf" = some wI
  wD : InData E wI.addr 2048
  bI : GInfo
  bG : E.glob? "np_b_buf" = some bI
  bD : InData E bI.addr 4096
  /-- The two scratch buffers do not overlap (distinct globals). -/
  wbDisj : wI.addr + 2048 ≤ bI.addr ∨ bI.addr + 4096 ≤ wI.addr
  tw : E.fn? "np_tw" = some gl_np_tw
  tb : E.fn? "np_tb" = some gl_np_tb
  bswap : E.fn? "w_bswap" = some gl_w_bswap
  store4 : E.fn? "w_store4" = some gl_w_store4
  store4s : E.fn? "w_store4_s" = some gl_w_store4_s
  lt : E.fn? "w_lt" = some gl_w_lt
  lts : E.fn? "w_lt_s" = some gl_w_lt_s
  gt : E.fn? "w_gt" = some gl_w_gt
  sub : E.fn? "w_sub" = some gl_w_sub
  subs : E.fn? "w_sub_s" = some gl_w_sub_s
  lbe : E.fn? "w_load_be32" = some gl_w_load_be32
  lbes : E.fn? "w_load_be32_s" = some gl_w_load_be32_s
  sbe : E.fn? "w_store_be32" = some gl_w_store_be32
  sbes : E.fn? "w_store_be32_s" = some gl_w_store_be32_s
  fbe : E.fn? "w_from_be" = some gl_w_from_be
  fbes : E.fn? "w_from_be_s" = some gl_w_from_be_s
  tobe : E.fn? "w_to_be" = some gl_w_to_be
  max32 : E.fn? "hd_is_max32" = some gl_hd_is_max32
  consume : E.fn? "np_t20_consume" = some gl_np_t20_consume

/-- np_tw(k)'s address: the k-th 32-byte word of np_w_buf. -/
def Cx.tw' {E : Env} (C : Cx E) (k : Nat) : Nat := C.wI.addr + 32 * k
/-- np_tb(k)'s address: the k-th 32-byte word of np_b_buf's second half. -/
def Cx.tb' {E : Env} (C : Cx E) (k : Nat) : Nat := C.bI.addr + 2048 + 32 * k

theorem ofNat_toNat_lt {n : Nat} (h : n < 2 ^ 64) : (BitVec.ofNat 64 n).toNat = n := by
  rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt h]

theorem intr_bswap' {E : Env} {s : State} {a : Word} : intrinsic E .bswap [a] s = .ok (bswap64 a) s := rfl
theorem intr_wsub' {E : Env} {s : State} {a b : Word} : intrinsic E .wsub [a, b] s = .ok (a - b) s := rfl
theorem intr_wadd' {E : Env} {s : State} {a b : Word} : intrinsic E .wadd [a, b] s = .ok (a + b) s := rfl
theorem intr_variant' {E : Env} {s : State} {e c : String} {v : Nat} :
    intrinsic E (.variant e c v) [] s = .ok (BitVec.ofNat 64 v) s := rfl
theorem intr_load8' {E : Env} {s : State} {a : Word} (h1 : dataBase ≤ a.toNat) (h2 : a.toNat + 1 ≤ E.dataEnd) :
    intrinsic E .load8 [a] s = .ok (s.mem.read8 a.toNat) s := by
  simp only [intrinsic, valid_of_data h1 h2, ite_true]
theorem binop_bor' {a b : Word} {s : State} : binop .bor a b s = .ok (a ||| b) s := rfl
theorem bool_or (p q : Bool) : Tl0.bool p ||| Tl0.bool q = Tl0.bool (p || q) := by cases p <;> cases q <;> rfl

/-- sx_red, then the intrinsics the extract uses and sx_red again. -/
syntax "gx_red" : tactic
macro_rules
  | `(tactic| gx_red) => `(tactic| (
    (try sx_red)
    (try simp (disch := sx_arith) only [intr_load8', intr_bswap', intr_wsub', intr_wadd', intr_variant', binop_bor',
      bool_or, BitVec.add_zero])
    (try sx_red)))

/-- sx_step with gx_red, and return f(args). -/
syntax "gx_step" : tactic
macro_rules
  | `(tactic| gx_step) => `(tactic| first
    | (apply sx_nil; gx_red)
    | (apply sx_ret_call'; gx_red)
    | (apply sx_decl_call'; gx_red)
    | (apply sx_decl'; gx_red)
    | (apply sx_assign'; gx_red)
    | (apply sx_expr_call'; gx_red)
    | (apply sx_expr'; gx_red)
    | (apply sx_ite'; gx_red)
    | (apply sx_ret'; gx_red)
    | (apply sx_while'; gx_red))

section rules
variable {E : Env} {rest : List Stmt} {σ : State} {Q : Post Flow}

/-- if f(args) { t } else { e }: the call, then the branch its value picks. -/
theorem sx_ite_cv {g : String} {args : List Expr} {t f : List Stmt} {vs : List Word} {σ1 : State}
    (ha : pes E args σ = some (vs, σ1))
    (h : Wp E (.call g vs) σ1 (Post.bind (fun cv s =>
      if cv ≠ 0 then Wp E (.stmts t) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
      else Wp E (.stmts f) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) Q)) :
    Wp E (.stmts (.ite (.call g args) t f :: rest)) σ Q := by
  rw [wp_seq, wp_ite, wp_callExpr, wp_args_pes ha]
  exact h

theorem sx_ite_cv' {g : String} {args : List Expr} {t f : List Stmt}
    (h : match pes E args σ with
      | some (vs, σ1) => Wp E (.call g vs) σ1 (Post.bind (fun cv s =>
          if cv ≠ 0 then Wp E (.stmts t) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))
          else Wp E (.stmts f) s (Post.scope s.locals.length (Post.seq (fun s => Wp E (.stmts rest) s Q) Q))) Q)
      | none => False) :
    Wp E (.stmts (.ite (.call g args) t f :: rest)) σ Q := by
  split at h
  · exact sx_ite_cv (by assumption) h
  · exact h.elim

end rules

theorem tw_spec {E : Env} (C : Cx E) (s : State) (k : Word) (hk : k.toNat < 64) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "np_tw" [k]) s (fun o τ => ∃ v : Word, o = .ok v ∧ v.toNat = C.tw' k.toNat ∧ τ = s) := by
  obtain ⟨h1, h2, h3⟩ := C.wD
  apply sx_call C.tw rfl hdep
  simp only [gl_np_tw]
  apply sx_ret'
  simp only [pe, pes, C.wG, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq,
    or_self, State.enter, List.zip_cons_cons, List.zip_nil_right, List.reverse_cons, List.reverse_nil,
    List.nil_append, List.cons_append]
  have hm : (32#64).toNat * k.toNat < 2 ^ 64 := by simp only [BitVec.toNat_ofNat]; omega
  simp only [binop_mul_ok hm]
  have ha : (BitVec.ofNat 64 C.wI.addr).toNat + (32#64 * k).toNat < 2 ^ 64 := by
    simp only [BitVec.toNat_mul, BitVec.toNat_ofNat]; omega
  simp only [binop_add_ok ha, Post.leave_ok, Flow.value]
  refine ⟨_, rfl, ?_, rfl⟩
  simp only [BitVec.toNat_add, BitVec.toNat_mul, BitVec.toNat_ofNat, Cx.tw']
  omega

theorem tb_spec {E : Env} (C : Cx E) (s : State) (k : Word) (hk : k.toNat ≤ 31) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "np_tb" [k]) s (fun o τ => ∃ v : Word, o = .ok v ∧ v.toNat = C.tb' k.toNat ∧ τ = s) := by
  obtain ⟨h1, h2, h3⟩ := C.bD
  apply sx_call C.tb rfl hdep
  simp only [gl_np_tb]
  apply sx_ret'
  simp only [pe, pes, C.bG, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq,
    or_self, State.enter, List.zip_cons_cons, List.zip_nil_right, List.reverse_cons, List.reverse_nil,
    List.nil_append, List.cons_append]
  have ha1 : (BitVec.ofNat 64 C.bI.addr).toNat + (2048#64).toNat < 2 ^ 64 := by
    simp only [BitVec.toNat_ofNat]; omega
  have hm : (32#64).toNat * k.toNat < 2 ^ 64 := by simp only [BitVec.toNat_ofNat]; omega
  simp only [binop_add_ok ha1, binop_mul_ok hm, lookupLocal, beq_iff_eq, ite_true]
  have ha : (BitVec.ofNat 64 C.bI.addr + 2048#64).toNat + (32#64 * k).toNat < 2 ^ 64 := by
    simp only [BitVec.toNat_add, BitVec.toNat_mul, BitVec.toNat_ofNat]; omega
  simp only [binop_add_ok ha, Post.leave_ok, Flow.value, lookupLocal, beq_iff_eq, ite_true, binop_mul_ok hm]
  refine ⟨_, rfl, ?_, rfl⟩
  simp only [BitVec.toNat_add, BitVec.toNat_mul, BitVec.toNat_ofNat, Cx.tb']
  omega

theorem store4_spec {E : Env} (C : Cx E) (s : State) (d l0 l1 l2 l3 : Word) (hd : InData E d.toNat 32)
    (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "w_store4" [d, l0, l1, l2, l3]) s
      (fun o τ => o = .ok 0 ∧ τ = { s with mem := write4 s.mem d.toNat l0 l1 l2 l3 }) := by
  obtain ⟨hd1, hd2, hd3⟩ := hd
  apply sx_call C.store4 rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_store4]
  gx_step
  apply sx_call C.store4s rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_store4_s]
  repeat gx_step
  exact ⟨rfl, rfl⟩

set_option maxHeartbeats 4000000 in
/-- w_load_be32(d, p): the four big-endian 8-byte groups at p, bswapped, as d's limbs, the last lowest. -/
theorem load_be32_spec {E : Env} (C : Cx E) (s : State) (d p : Word) (hd : InData E d.toNat 32)
    (hp : InData E p.toNat 32) (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "w_load_be32" [d, p]) s (fun o τ => o = .ok 0 ∧ τ = { s with mem := (write4 s.mem d.toNat
      (bswap64 (s.mem.read64 (p.toNat + 24))) (bswap64 (s.mem.read64 (p.toNat + 16)))
      (bswap64 (s.mem.read64 (p.toNat + 8))) (bswap64 (s.mem.read64 p.toNat))) }) := by
  obtain ⟨hd1, hd2, hd3⟩ := hd
  obtain ⟨hp1, hp2, hp3⟩ := hp
  apply sx_call C.lbe rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_load_be32]
  gx_step
  apply sx_call C.lbes rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_load_be32_s]
  repeat gx_step
  exact ⟨rfl, rfl⟩

theorem write4_read {m : Mem} {d : Nat} {l0 l1 l2 l3 : Word} :
    (write4 m d l0 l1 l2 l3).read64 d = l0 ∧ (write4 m d l0 l1 l2 l3).read64 (d + 8) = l1 ∧
      (write4 m d l0 l1 l2 l3).read64 (d + 16) = l2 ∧ (write4 m d l0 l1 l2 l3).read64 (d + 24) = l3 := by
  simp only [write4]
  simp (disch := omega) only [Mem.read64_write64_same, Mem.read64_write64_far, and_self]

/-- What w_load_be32 leaves at d is the 32 big-endian bytes at p. -/
theorem W_load_be32 (m : Mem) (d p : Nat) :
    W (write4 m d (bswap64 (m.read64 (p + 24))) (bswap64 (m.read64 (p + 16))) (bswap64 (m.read64 (p + 8)))
      (bswap64 (m.read64 p))) d = beN m p 32 := by
  rw [write4_W, be32_eq]
  omega

set_option maxHeartbeats 4000000 in
/-- w_from_be(d, b, 0, 32): the 32 big-endian bytes at b, as the word d; nothing else changes. -/
theorem from_be32_spec {E : Env} (C : Cx E) (s : State) (d b : Word) (hd : InData E d.toNat 32)
    (hb : InData E b.toNat 32) (hdep : s.depth + 4 ≤ maxDepth) :
    Wp E (.call "w_from_be" [d, b, 0#64, 32#64]) s (fun o τ => o = .ok 0 ∧ ∃ m, τ = { s with mem := m } ∧
      W m d.toNat = beN s.mem b.toNat 32 ∧ ∀ x, (x < d.toNat ∨ d.toNat + 32 ≤ x) → m x = s.mem x) := by
  apply sx_call C.fbe rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_from_be]
  gx_step
  apply sx_call C.fbes rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_from_be_s]
  gx_step
  rw [if_pos (show ¬Tl0.bool (32#64 == 32#64) = 0 by decide)]
  gx_step
  refine (load_be32_spec C _ d b hd hb (by first | omega | (dsimp only; omega))).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  gx_red
  exact ⟨_, rfl, W_load_be32 _ _ _, fun x hx => write4_far _ _ _ _ _ _ x hx⟩

end Glue

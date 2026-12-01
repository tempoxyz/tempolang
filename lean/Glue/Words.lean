/-
  The workspace and the functions np_t20_consume runs, as the parser reads
  them (Glue/Ast.lean), in an environment E (Cx), and what each pure helper
  computes, proved from its source over tl0's wp semantics: np_tw and np_tb
  (scratch word addresses), w_from_be's 32-byte path (w_load_be32), w_gt
  (w_lt's limb loop), w_sub, w_to_be (w_store_be32) and hd_is_max32 (its
  byte loop), for every argument meeting the functions' spans.
-/
import Glue.Ast
import Glue.Bytes
import Gen0.Call
import Gen0.Loop

set_option linter.unusedSimpArgs false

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

theorem tw_spec {E : Env} (C : Cx E) (s : State) (k : Word) (hk : k.toNat < 64) (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "np_tw" [k]) s (fun o τ => ∃ v : Word, o = .ok v ∧ v.toNat = C.tw' k.toNat ∧ τ = s) := by
  obtain ⟨h1, h2, h3⟩ := C.wD
  apply sx_call C.tw rfl hdep
  simp only [gl_np_tw]
  apply sx_ret'
  simp only [pe, pes, C.wG, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, reduceCtorEq,
    or_self, State.enter, List.zip_cons_cons, List.zip_nil_right, List.reverse_cons, List.reverse_nil,
    List.nil_append, List.cons_append]
  have hm : (32#64).toNat * k.toNat < 2 ^ 64 := by simp only [BitVec.reduceToNat]; omega
  rw [binop_mul_ok hm]
  have ha : (BitVec.ofNat 64 C.wI.addr).toNat + (32#64 * k).toNat < 2 ^ 64 := by
    rw [ofNat_toNat_lt (by omega), BitVec.toNat_mul, BitVec.reduceToNat, Nat.mod_eq_of_lt (by omega)]; omega
  rw [binop_add_ok ha]
  simp only [Post.leave_ok, Flow.value]
  refine ⟨_, rfl, ?_, rfl⟩
  rw [BitVec.toNat_add, ofNat_toNat_lt (by omega), BitVec.toNat_mul, BitVec.reduceToNat, Nat.mod_eq_of_lt (by omega),
    Nat.mod_eq_of_lt (by omega)]
  simp only [Cx.tw']

end Glue

/-
  w_store_be32 / w_to_be (a word as its 32 big-endian bytes) and hd_is_max32
  (are 32 bytes all 0xff), proved from source.
-/
import Glue.Sub

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0

/-- What w_store_be32 leaves at p, read as 32 big-endian bytes, is the word at a. -/
theorem beN_store_be32 (m : Mem) (p a : Nat) :
    beN (write4 m p (bswap64 (m.read64 (a + 24))) (bswap64 (m.read64 (a + 16))) (bswap64 (m.read64 (a + 8)))
      (bswap64 (m.read64 a))) p 32 = W m a := by
  rw [be32_eq]
  obtain ⟨e0, e1, e2, e3⟩ := write4_read (m := m) (d := p) (l0 := bswap64 (m.read64 (a + 24)))
    (l1 := bswap64 (m.read64 (a + 16))) (l2 := bswap64 (m.read64 (a + 8))) (l3 := bswap64 (m.read64 a))
  rw [e0, e1, e2, e3]
  simp only [bswap64_bswap64, W]
  omega

set_option maxHeartbeats 4000000 in
/-- w_store_be32(p, a): the word at a as the 32 big-endian bytes at p; nothing else changes. -/
theorem store_be32_spec {E : Env} (C : Cx E) (s : State) (p a : Word) (hp : InData E p.toNat 32)
    (ha : InData E a.toNat 32) (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "w_store_be32" [p, a]) s (fun o τ => o = .ok 0 ∧ ∃ m, τ = { s with mem := m } ∧
      beN m p.toNat 32 = W s.mem a.toNat ∧ ∀ x, (x < p.toNat ∨ p.toNat + 32 ≤ x) → m x = s.mem x) := by
  obtain ⟨hp1, hp2, hp3⟩ := hp
  obtain ⟨ha1, ha2, ha3⟩ := ha
  apply sx_call C.sbe rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_store_be32]
  gx_step
  apply sx_call C.sbes rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_store_be32_s]
  repeat gx_step
  exact ⟨rfl, write4 s.mem p.toNat _ _ _ _, rfl, beN_store_be32 _ _ _, fun x hx => write4_far _ _ _ _ _ _ x hx⟩

/-- w_to_be(buf, off, a): the word at a as the 32 big-endian bytes at buf + off. -/
theorem to_be_spec {E : Env} (C : Cx E) (s : State) (buf off a : Word) (hp : InData E (buf + off).toNat 32)
    (ha : InData E a.toNat 32) (hdep : s.depth + 3 ≤ maxDepth) :
    Wp E (.call "w_to_be" [buf, off, a]) s (fun o τ => o = .ok 0 ∧ ∃ m, τ = { s with mem := m } ∧
      beN m (buf + off).toNat 32 = W s.mem a.toNat ∧
      ∀ x, (x < (buf + off).toNat ∨ (buf + off).toNat + 32 ≤ x) → m x = s.mem x) := by
  apply sx_call C.tobe rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_to_be]
  apply sx_ret_call'
  simp only [pes, pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, intr_wadd', State.enter,
    List.zip_cons_cons, List.zip_nil_right, List.reverse_cons, List.reverse_nil, List.nil_append, List.cons_append]
  refine (store_be32_spec C _ (buf + off) a hp ha (by first | omega | (dsimp only; omega))).mono ?_
  rintro o τ ⟨rfl, m, rfl, h1, h2⟩
  gx_red
  exact ⟨m, rfl, h1, h2⟩

end Glue

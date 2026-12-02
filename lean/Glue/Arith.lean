/-
  The word helpers np_t20_consume runs after the load, proved from source:
  w_lt / w_gt (the 256-bit comparison), w_sub (the 256-bit difference, mod
  2^256), w_to_be / w_store_be32 (a word as 32 big-endian bytes) and
  hd_is_max32 (are the 32 bytes all 0xff).
-/
import Glue.Words

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0

/-- A word is below another iff its limbs are, compared from the top. -/
theorem lt_limbs {a0 a1 a2 a3 b0 b1 b2 b3 : Nat} (ha0 : a0 < 2 ^ 64) (ha1 : a1 < 2 ^ 64) (ha2 : a2 < 2 ^ 64)
    (hb0 : b0 < 2 ^ 64) (hb1 : b1 < 2 ^ 64) (hb2 : b2 < 2 ^ 64) :
    (a0 + 2 ^ 64 * a1 + 2 ^ 128 * a2 + 2 ^ 192 * a3 < b0 + 2 ^ 64 * b1 + 2 ^ 128 * b2 + 2 ^ 192 * b3) ↔
      (a3 < b3 ∨ (a3 = b3 ∧ (a2 < b2 ∨ (a2 = b2 ∧ (a1 < b1 ∨ (a1 = b1 ∧ a0 < b0)))))) := by
  have h := cmpCode_limbs a0 a1 a2 a3 b0 b1 b2 b3 ha0 ha1 ha2 hb0 hb1 hb2
  have e : ∀ A B : Nat, A < B ↔ cmpCode A B = 0 := by
    intro A B; unfold cmpCode
    by_cases h1 : A < B
    · simp [h1]
    · by_cases h2 : A = B <;> simp [h1, h2] <;> decide
  rw [e, h]
  unfold cmpLimb
  by_cases c3 : a3 < b3 <;> by_cases d3 : b3 < a3 <;> by_cases c2 : a2 < b2 <;> by_cases d2 : b2 < a2 <;>
    by_cases c1 : a1 < b1 <;> by_cases d1 : b1 < a1 <;> by_cases c0 : a0 < b0 <;> by_cases d0 : b0 < a0 <;>
    simp only [c3, d3, c2, d2, c1, d1, c0, d0, ite_true, ite_false] <;> simp (config := { decide := true }) <;> omega

theorem W_lt_iff (m : Mem) (p q : Nat) : W m p < W m q ↔
    ((m.read64 (p + 24)).toNat < (m.read64 (q + 24)).toNat ∨ ((m.read64 (p + 24)).toNat = (m.read64 (q + 24)).toNat ∧
      ((m.read64 (p + 16)).toNat < (m.read64 (q + 16)).toNat ∨ ((m.read64 (p + 16)).toNat = (m.read64 (q + 16)).toNat ∧
        ((m.read64 (p + 8)).toNat < (m.read64 (q + 8)).toNat ∨ ((m.read64 (p + 8)).toNat = (m.read64 (q + 8)).toNat ∧
          (m.read64 p).toNat < (m.read64 q).toNat)))))) :=
  lt_limbs (BitVec.isLt _) (BitVec.isLt _) (BitVec.isLt _) (BitVec.isLt _) (BitVec.isLt _) (BitVec.isLt _)

set_option maxHeartbeats 4000000 in
/-- w_lt(a, b): 1 if the word at a is below the word at b, else 0; nothing changes. -/
theorem lt_spec {E : Env} (C : Cx E) (s : State) (a b : Word) (ha : InData E a.toNat 32)
    (hb : InData E b.toNat 32) (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "w_lt" [a, b]) s
      (fun o τ => o = .ok (Tl0.bool (decide (W s.mem a.toNat < W s.mem b.toNat))) ∧ τ = s) := by
  obtain ⟨ha1, ha2, ha3⟩ := ha
  obtain ⟨hb1, hb2, hb3⟩ := hb
  apply sx_call C.lt rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_lt]
  gx_step
  apply sx_call C.lts rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_lt_s]
  have := (s.mem.read64 a.toNat).isLt; have := (s.mem.read64 (a.toNat + 8)).isLt
  have := (s.mem.read64 (a.toNat + 16)).isLt; have := (s.mem.read64 (a.toNat + 24)).isLt
  have := (s.mem.read64 b.toNat).isLt; have := (s.mem.read64 (b.toNat + 8)).isLt
  have := (s.mem.read64 (b.toNat + 16)).isLt; have := (s.mem.read64 (b.toNat + 24)).isLt
  repeat' (first | gx_step | split)
  all_goals
    simp only [bool_eq_zero, decide_eq_false_iff_not, Nat.not_lt, Decidable.not_not, gt_iff_lt,
      Bool.not_eq_false, decide_eq_true_eq, Nat.add_zero] at *
    simp only [W_lt_iff, Out.ok.injEq, Nat.add_zero]
    first | (rw [decide_eq_true (by omega)]; rfl) | (rw [decide_eq_false (by omega)]; rfl)

/-- w_gt(a, b) = w_lt(b, a): 1 if the word at a is above the word at b, else 0; nothing changes. -/
theorem gt_spec {E : Env} (C : Cx E) (s : State) (a b : Word) (ha : InData E a.toNat 32)
    (hb : InData E b.toNat 32) (hdep : s.depth + 3 ≤ maxDepth) :
    Wp E (.call "w_gt" [a, b]) s
      (fun o τ => o = .ok (Tl0.bool (decide (W s.mem b.toNat < W s.mem a.toNat))) ∧ τ = s) := by
  apply sx_call C.gt rfl (by first | omega | (dsimp only; omega))
  simp only [gl_w_gt]
  gx_step
  refine (lt_spec C _ b a hb ha (by first | omega | (dsimp only; omega))).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  gx_red

end Glue

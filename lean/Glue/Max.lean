/-
  hd_is_max32(p): 1 if the 32 bytes at p are all 0xff (the big-endian word
  is 2^256 - 1), else 0; proved from source over its fuelled loop.
-/
import Glue.Store
import Gen0.Loop

set_option linter.unusedSimpArgs false
set_option linter.unusedVariables false

namespace Glue
open Tl0 Gen0

set_option maxHeartbeats 4000000 in
/-- hd_is_max32(p): 1 iff the 32 big-endian bytes at p are 2^256 - 1; nothing changes. -/
theorem max32_spec {E : Env} (C : Cx E) (s : State) (p : Word) (hp : InData E p.toNat 32)
    (hdep : s.depth + 1 ≤ maxDepth) :
    Wp E (.call "hd_is_max32" [p]) s
      (fun o τ => o = .ok (Tl0.bool (decide (beN s.mem p.toNat 32 = 2 ^ 256 - 1))) ∧ τ = s) := by
  obtain ⟨h1, h2, h3⟩ := hp
  apply sx_call C.max32 rfl hdep
  simp only [gl_hd_is_max32]
  gx_step
  refine sx_while_inv (fun k st => ∃ i : Word, k + i.toNat = 32 ∧
      st = State.mk s.mem [("i", i), ("p", p)] s.carry s.arenaCur (s.depth + 1) s.events ∧ ∀ j, j < i.toNat → (s.mem (p.toNat + j)).toNat = 255)
    ⟨0#64, rfl, rfl, fun j hj => by simp at hj⟩ ?_
  rintro k st ⟨i, hki, rfl, hall⟩
  have hi : i.toNat ≤ 32 := by omega
  rw [wp_expr_pe (v := Tl0.bool (decide (i.toNat < 32))) (s' := State.mk s.mem [("i", i), ("p", p)] s.carry s.arenaCur (s.depth + 1) s.events)
    (by simp only [pe, lookupLocal, beq_iff_eq, String.reduceEq, ite_true, ite_false, binop_lt', BitVec.reduceToNat,
      reduceCtorEq, or_self])]
  simp only [Post.bind]
  by_cases hc : i.toNat < 32
  · obtain ⟨k', rfl⟩ : ∃ k', k = k' + 1 := ⟨k - 1, by omega⟩
    simp only [hc, decide_true, show ¬ (Tl0.bool true = 0) by decide, ite_false]
    gx_step
    have hpi : (p + i).toNat = p.toNat + i.toNat := by rw [BitVec.toNat_add]; omega
    rw [hpi]
    by_cases hb : (s.mem (p.toNat + i.toNat)).toNat = 255
    · have e : s.mem.read8 (p.toNat + i.toNat) = 255#64 := by
        apply BitVec.eq_of_toNat_eq; simp only [Mem.read8, BitVec.toNat_setWidth, hb]; rfl
      rw [e]
      simp only [show (255#64 != 255#64) = false by decide, show Tl0.bool false = 0 by decide, not_true_eq_false,
        ite_false]
      apply sx_nil
      gx_red
      gx_step
      apply sx_nil
      gx_red
      refine ⟨i + 1#64, ?_, rfl, fun j hj => ?_⟩
      · rw [BitVec.toNat_add]; simp only [BitVec.reduceToNat]; omega
      · have : j < i.toNat + 1 := by rw [BitVec.toNat_add] at hj; simp only [BitVec.reduceToNat] at hj; omega
        by_cases hji : j < i.toNat
        · exact hall j hji
        · rw [show j = i.toNat by omega]; exact hb
    · have e : (s.mem.read8 (p.toNat + i.toNat) != 255#64) = true := by
        simp only [bne_iff_ne, ne_eq]; intro h; apply hb
        have := congrArg BitVec.toNat h
        have hlt := (s.mem (p.toNat + i.toNat)).isLt
        simp only [Mem.read8, BitVec.toNat_setWidth, BitVec.reduceToNat] at this
        omega
      rw [e]
      simp only [show ¬ (Tl0.bool true = 0) by decide, not_false_eq_true, ite_true]
      gx_step
      rw [decide_eq_false (fun h => hb ((beN_max _ _ 32).1 h i.toNat hc))]
      rfl
  · simp only [hc, decide_false, show Tl0.bool false = 0 by decide, ite_true]
    gx_step
    rw [decide_eq_true ((beN_max _ _ 32).2 (fun j hj => hall j (by omega)))]
    rfl

end Glue

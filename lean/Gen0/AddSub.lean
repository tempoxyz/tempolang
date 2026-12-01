/-
  node/pc_lg.tl's lr_add and lr_sub, proved from their source: four
  add-with-carry (subtract-with-borrow) steps are one 256-bit add (subtract)
  modulo 2^256, written to d through lr_set, returning the carry (borrow) out.
-/
import Gen0.Word

set_option linter.unusedSimpArgs false

namespace Gen0
open Tl0

/-- 1 if p, else 0. -/
abbrev ind (p : Prop) [Decidable p] : Nat := if p then 1 else 0

theorem adc_toNat (x y : Word) (c : Nat) (hc : c ≤ 1) (h : (BitVec.ofNat 64 c).toNat = c) :
    (x + y + BitVec.ofNat 64 c).toNat = x.toNat + y.toNat + c - 2 ^ 64 * ind (x.toNat + y.toNat + c ≥ 2 ^ 64) := by
  have := x.isLt; have := y.isLt
  rw [BitVec.toNat_add, BitVec.toNat_add, h]
  by_cases h2 : x.toNat + y.toNat + c ≥ 2 ^ 64 <;> simp only [ind, h2, ite_true, ite_false] <;> omega

theorem bool_ofNat (p : Bool) : Tl0.bool p = BitVec.ofNat 64 (if p then 1 else 0) := by cases p <;> rfl

/-- Four add-with-carry steps are one 256-bit add. -/
theorem adc4 (x0 x1 x2 x3 y0 y1 y2 y3 : Word) :
    let c1 := decide (x0.toNat + y0.toNat + 0 ≥ 2 ^ 64)
    let c2 := decide (x1.toNat + y1.toNat + (Tl0.bool c1).toNat ≥ 2 ^ 64)
    let c3 := decide (x2.toNat + y2.toNat + (Tl0.bool c2).toNat ≥ 2 ^ 64)
    let c4 := decide (x3.toNat + y3.toNat + (Tl0.bool c3).toNat ≥ 2 ^ 64)
    let X := x0.toNat + 2 ^ 64 * x1.toNat + 2 ^ 128 * x2.toNat + 2 ^ 192 * x3.toNat
    let Y := y0.toNat + 2 ^ 64 * y1.toNat + 2 ^ 128 * y2.toNat + 2 ^ 192 * y3.toNat
    (x0 + y0 + 0#64).toNat + 2 ^ 64 * (x1 + y1 + Tl0.bool c1).toNat + 2 ^ 128 * (x2 + y2 + Tl0.bool c2).toNat +
        2 ^ 192 * (x3 + y3 + Tl0.bool c3).toNat = (X + Y) % 2 ^ 256 ∧
      Tl0.bool c4 = Tl0.bool (decide (2 ^ 256 ≤ X + Y)) := by
  intro c1 c2 c3 c4 X Y
  have := x0.isLt; have := x1.isLt; have := x2.isLt; have := x3.isLt
  have := y0.isLt; have := y1.isLt; have := y2.isLt; have := y3.isLt
  rw [show (0#64 : Word) = BitVec.ofNat 64 0 from rfl, bool_ofNat c1, bool_ofNat c2, bool_ofNat c3,
    adc_toNat _ _ _ (by omega) rfl, adc_toNat _ _ _ (by split <;> omega) (by split <;> rfl),
    adc_toNat _ _ _ (by split <;> omega) (by split <;> rfl), adc_toNat _ _ _ (by split <;> omega) (by split <;> rfl)]
  simp only [c4, c3, c2, c1, X, Y, toNat_bool', ind]
  simp only [Nat.reducePow, Nat.add_zero, decide_eq_true_eq] at *
  constructor
  · repeat' split
    all_goals omega
  · congr 1
    repeat' split
    all_goals simp_all <;> omega

theorem lr_add_spec {E : Env} (hE : E.fn? "lr_add" = some g0_lr_add) (hS : E.fn? "lr_set" = some g0_lr_set)
    (s : State) (d a b : Word) (hd : InData E d.toNat 32) (ha : InData E a.toNat 32) (hb : InData E b.toNat 32)
    (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "lr_add" [d, a, b]) s
      (WordOut s d.toNat ((W s.mem a.toNat + W s.mem b.toNat) % 2 ^ 256)
        (Tl0.bool (decide (2 ^ 256 ≤ W s.mem a.toNat + W s.mem b.toNat)))) := by
  have hd' := hd
  obtain ⟨h1, h2, h3⟩ := hd; obtain ⟨ha1, ha2, ha3⟩ := ha; obtain ⟨hb1, hb2, hb3⟩ := hb
  apply sx_call hE rfl (by omega)
  simp only [g0_lr_add]
  repeat sx_step
  refine (lr_set_spec hS _ _ _ _ _ _ hd' (by dsimp only; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  obtain ⟨e1, e2⟩ := adc4 (s.mem.read64 a.toNat) (s.mem.read64 (a.toNat + 8)) (s.mem.read64 (a.toNat + 16))
    (s.mem.read64 (a.toNat + 24)) (s.mem.read64 b.toNat) (s.mem.read64 (b.toNat + 8)) (s.mem.read64 (b.toNat + 16))
    (s.mem.read64 (b.toNat + 24))
  refine ⟨?_, _, _, rfl, ?_, fun x hx => write4_far _ _ _ _ _ _ x hx⟩
  · simp only [W]; exact congrArg Out.ok e2
  · rw [write4_W]; simp only [W]; exact e1

theorem sbb_toNat (x y : Word) (c : Nat) (hc : c ≤ 1) (h : (BitVec.ofNat 64 c).toNat = c) :
    (x - y - BitVec.ofNat 64 c).toNat = x.toNat + 2 ^ 64 * ind (x.toNat < y.toNat + c) - y.toNat - c := by
  have := x.isLt; have := y.isLt
  rw [BitVec.toNat_sub, BitVec.toNat_sub, h]
  by_cases h2 : x.toNat < y.toNat + c <;> simp only [ind, h2, ite_true, ite_false] <;> omega

/-- Four subtract-with-borrow steps are one 256-bit subtraction modulo 2^256. -/
theorem sbb4 (x0 x1 x2 x3 y0 y1 y2 y3 : Word) :
    let c1 := decide (x0.toNat < y0.toNat + 0)
    let c2 := decide (x1.toNat < y1.toNat + (Tl0.bool c1).toNat)
    let c3 := decide (x2.toNat < y2.toNat + (Tl0.bool c2).toNat)
    let c4 := decide (x3.toNat < y3.toNat + (Tl0.bool c3).toNat)
    let X := x0.toNat + 2 ^ 64 * x1.toNat + 2 ^ 128 * x2.toNat + 2 ^ 192 * x3.toNat
    let Y := y0.toNat + 2 ^ 64 * y1.toNat + 2 ^ 128 * y2.toNat + 2 ^ 192 * y3.toNat
    (x0 - y0 - 0#64).toNat + 2 ^ 64 * (x1 - y1 - Tl0.bool c1).toNat + 2 ^ 128 * (x2 - y2 - Tl0.bool c2).toNat +
        2 ^ 192 * (x3 - y3 - Tl0.bool c3).toNat = (2 ^ 256 + X - Y) % 2 ^ 256 ∧
      Tl0.bool c4 = Tl0.bool (decide (X < Y)) := by
  intro c1 c2 c3 c4 X Y
  have := x0.isLt; have := x1.isLt; have := x2.isLt; have := x3.isLt
  have := y0.isLt; have := y1.isLt; have := y2.isLt; have := y3.isLt
  rw [show (0#64 : Word) = BitVec.ofNat 64 0 from rfl, bool_ofNat c1, bool_ofNat c2, bool_ofNat c3,
    sbb_toNat _ _ _ (by omega) rfl, sbb_toNat _ _ _ (by split <;> omega) (by split <;> rfl),
    sbb_toNat _ _ _ (by split <;> omega) (by split <;> rfl), sbb_toNat _ _ _ (by split <;> omega) (by split <;> rfl)]
  simp only [c4, c3, c2, c1, X, Y, toNat_bool', ind]
  simp only [Nat.reducePow, Nat.add_zero, decide_eq_true_eq] at *
  constructor
  · repeat' split
    all_goals omega
  · congr 1
    repeat' split
    all_goals simp_all <;> omega

theorem lr_sub_spec {E : Env} (hE : E.fn? "lr_sub" = some g0_lr_sub) (hS : E.fn? "lr_set" = some g0_lr_set)
    (s : State) (d a b : Word) (hd : InData E d.toNat 32) (ha : InData E a.toNat 32) (hb : InData E b.toNat 32)
    (hdep : s.depth + 2 ≤ maxDepth) :
    Wp E (.call "lr_sub" [d, a, b]) s
      (WordOut s d.toNat ((2 ^ 256 + W s.mem a.toNat - W s.mem b.toNat) % 2 ^ 256)
        (Tl0.bool (decide (W s.mem a.toNat < W s.mem b.toNat)))) := by
  have hd' := hd
  obtain ⟨h1, h2, h3⟩ := hd; obtain ⟨ha1, ha2, ha3⟩ := ha; obtain ⟨hb1, hb2, hb3⟩ := hb
  apply sx_call hE rfl (by omega)
  simp only [g0_lr_sub]
  repeat sx_step
  refine (lr_set_spec hS _ _ _ _ _ _ hd' (by dsimp only; omega)).mono ?_
  rintro o τ ⟨rfl, rfl⟩
  simp only [Post.bind_ok']
  repeat sx_step
  obtain ⟨e1, e2⟩ := sbb4 (s.mem.read64 a.toNat) (s.mem.read64 (a.toNat + 8)) (s.mem.read64 (a.toNat + 16))
    (s.mem.read64 (a.toNat + 24)) (s.mem.read64 b.toNat) (s.mem.read64 (b.toNat + 8)) (s.mem.read64 (b.toNat + 16))
    (s.mem.read64 (b.toNat + 24))
  refine ⟨?_, _, _, rfl, ?_, fun x hx => write4_far _ _ _ _ _ _ x hx⟩
  · simp only [W]; exact congrArg Out.ok e2
  · rw [write4_W]; simp only [W]; exact e1

/-- The difference when nothing is borrowed. -/
theorem sub_mod_of_le {A B : Nat} (hA : A < 2 ^ 256) (h : B ≤ A) : (2 ^ 256 + A - B) % 2 ^ 256 = A - B := by
  rw [show 2 ^ 256 + A - B = (A - B) + 2 ^ 256 by omega, Nat.add_mod_right, Nat.mod_eq_of_lt (by omega)]

end Gen0

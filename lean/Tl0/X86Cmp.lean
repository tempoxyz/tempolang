/-
  tl0c's x86-64 code for exec/word.tl's 256-bit unsigned comparison w_lt_s
  refines its tl0 semantics: Tl0.X86.Gen.w_lt_s.obligation
  (scripts/tl0tv.sh --lean), proved for the program of the parser's reading
  of w_lt_s.

  The loop runs four times at most (fuel 4), from the top limb down; one
  lemma (iter) covers an iteration at any limb k: the two loads, the carry
  checks of their address arithmetic (never taken under the @span
  contract), the compare and its three ends (return 1, return 0, next limb
  or, at k = 0, the loop's end). The run is the prologue, four iter
  applications and one epilogue (epi), with the value lt4: the first limb
  pair that differs decides, else 0.
-/
import Tl0.X86Clz
import Tl0.X86Gen.w_lt_s

namespace Tl0.X86.Cmp
open Tl0 Tl0.X86 Tl0.X86.Bit Tl0.X86.Clz

/-! ## Instructions with the flags a compare leaves -/

theorem st_cmpIz (r : Reg) (imm : Word) (next : Nat) (s : MState) :
    ∃ s', step (.aluMI .cmp (.reg r) imm) next s = some s' ∧ s'.rip = next ∧ s'.regs = s.regs ∧
      s'.mem = s.mem ∧ s'.cf = decide ((s.regs r).toNat < imm.toNat) ∧ s'.zf = decide (s.regs r - imm = 0) :=
  ⟨_, rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem st_cmpRz (r r2 : Reg) (next : Nat) (s : MState) :
    ∃ s', step (.aluMR .cmp (.reg r) r2) next s = some s' ∧ s'.rip = next ∧ s'.regs = s.regs ∧
      s'.mem = s.mem ∧ s'.cf = decide ((s.regs r).toNat < (s.regs r2).toNat) ∧
      s'.zf = decide (s.regs r - s.regs r2 = 0) :=
  ⟨_, rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem st_addRM (r b : Reg) (d : Word) (next : Nat) (s : MState) :
    ∃ s', step (.aluRM .add r (.mem b d)) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then s.regs r + s.mem.read64 (s.regs b + d).toNat else s.regs x) ∧
      s'.mem = s.mem ∧
      s'.cf = decide (2 ^ 64 ≤ (s.regs r).toNat + (s.mem.read64 (s.regs b + d).toNat).toNat) :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl, rfl⟩

/-! ## Values -/

/-- One limb pair's verdict: 1 when below. -/
def cmpv (x y : Word) : Word := if x.toNat < y.toNat then 0x0000000000000001#64 else 0x0000000000000000#64

/-- The first limb pair (from the top) that differs decides; equal is 0. -/
def lt4 (X Y : Nat → Word) : Word :=
  if X 3 ≠ Y 3 then cmpv (X 3) (Y 3) else if X 2 ≠ Y 2 then cmpv (X 2) (Y 2) else
  if X 1 ≠ Y 1 then cmpv (X 1) (Y 1) else cmpv (X 0) (Y 0)

theorem sub1 (k : Nat) (hk : k < 4) : BitVec.ofNat 64 (k + 1) - 0x0000000000000001#64 = BitVec.ofNat 64 k := by
  match k, hk with
  | 0, _ => rfl
  | 1, _ => rfl
  | 2, _ => rfl
  | 3, _ => rfl

theorem shl3 (k : Nat) (hk : k < 4) : shiftR .shl (BitVec.ofNat 64 k) (3 % 64) = BitVec.ofNat 64 (8 * k) := by
  match k, hk with
  | 0, _ => rfl
  | 1, _ => rfl
  | 2, _ => rfl
  | 3, _ => rfl

theorem addr (a : Word) (k : Nat) (hk : k < 4) (ha : a.toNat + 32 < 18446744073709551616) :
    (BitVec.ofNat 64 (8 * k) + a).toNat = a.toNat + 8 * k := by
  rw [BitVec.toNat_add, BitVec.toNat_ofNat]
  simp only [Nat.reducePow]
  omega

theorem nocarry (a : Word) (k : Nat) (hk : k < 4) (ha : a.toNat + 32 < 18446744073709551616) :
    decide (2 ^ 64 ≤ (BitVec.ofNat 64 (8 * k)).toNat + a.toNat) = false := by
  rw [BitVec.toNat_ofNat]
  simp only [Nat.reducePow, decide_eq_false_iff_not]
  omega

theorem ofNat_ne (k : Nat) (hk : k < 4) (h : k ≠ 0) : ¬ (BitVec.ofNat 64 k - 0x0000000000000000#64 = 0) := by
  match k, hk, h with
  | 1, _, _ => decide
  | 2, _, _ => decide
  | 3, _, _ => decide

/-! ## The machine -/

def code : Code := [(4199471, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4199472, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4199475, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x0000000000000040#64, 7),
 (4199482, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffd8#64) 3, 7),
 (4199489, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffc8#64) 0, 7),
 (4199496, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffd0#64) 1, 7),
 (4199503, Tl0.X86.Insn.movImm 6 0x0000000000000004#64, 5),
 (4199508, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 0x0000000000000000#64, 7),
 (4199515, Tl0.X86.Insn.jcc (Tl0.X86.Cond.be) 104, 6),
 (4199521, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 6) 0x0000000000000001#64, 7),
 (4199528, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4199531, Tl0.X86.Insn.shiftI (Tl0.X86.ShiftOp.shl) (Tl0.X86.Operand.reg 0) 3, 4),
 (4199535, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.add) 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffd0#64), 7),
 (4199542, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-5005), 6),
 (4199548, Tl0.X86.Insn.movRM 3 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4199551, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4199554, Tl0.X86.Insn.shiftI (Tl0.X86.ShiftOp.shl) (Tl0.X86.Operand.reg 0) 3, 4),
 (4199558, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.add) 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffc8#64), 7),
 (4199565, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-5028), 6),
 (4199571, Tl0.X86.Insn.movRM 7 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4199574, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 3) 7, 3),
 (4199577, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) 10, 6),
 (4199583, Tl0.X86.Insn.movImm 0 0x0000000000000001#64, 5),
 (4199588, Tl0.X86.Insn.jmp 47, 5),
 (4199593, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 3) 7, 3),
 (4199596, Tl0.X86.Insn.jcc (Tl0.X86.Cond.be) 10, 6),
 (4199602, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4199607, Tl0.X86.Insn.jmp 28, 5),
 (4199612, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 0x0000000000000000#64, 7),
 (4199619, Tl0.X86.Insn.jcc (Tl0.X86.Cond.a) (-104), 6),
 (4199625, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4199630, Tl0.X86.Insn.jmp 5, 5),
 (4199635, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4199640, Tl0.X86.Insn.movRM 3 (Tl0.X86.Operand.mem 5 0xffffffffffffffd8#64), 7),
 (4199647, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4199650, Tl0.X86.Insn.pop 5, 1),
 (4199651, Tl0.X86.Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_lt_s.seg] = some code := by decide

/-- The frame: every register but rax, rbx, rsi and rdi. -/
abbrev Fr (s : MState) (G : Reg → Word) : Prop := ∀ r, r ≠ 0 → r ≠ 3 → r ≠ 6 → r ≠ 7 → s.regs r = G r

set_option maxHeartbeats 8000000 in
/-- One iteration at limb k, from the body's first instruction. -/
theorem iter {Q : MState → Prop} (M : Mem) (G : Reg → Word) (a b : Word) (k : Nat) (hk : k < 4)
    (s : MState) (hrip : s.rip = 4199521) (hsi : s.regs 6 = BitVec.ofNat 64 (k + 1)) (hM : s.mem = M)
    (hG : Fr s G)
    (ha : M.read64 (G 5 + 0xffffffffffffffd0#64).toNat = a)
    (hb : M.read64 (G 5 + 0xffffffffffffffc8#64).toNat = b)
    (hav : a.toNat + 32 < 18446744073709551616) (hbv : b.toNat + 32 < 18446744073709551616)
    (kret : (M.read64 (a.toNat + 8 * k) ≠ M.read64 (b.toNat + 8 * k) ∨ k = 0) → ∀ s' : MState,
      s'.rip = 4199640 → s'.regs 0 = cmpv (M.read64 (a.toNat + 8 * k)) (M.read64 (b.toNat + 8 * k)) →
      Fr s' G → s'.mem = M → Reach code s' Q)
    (knext : M.read64 (a.toNat + 8 * k) = M.read64 (b.toNat + 8 * k) → k ≠ 0 → ∀ s' : MState,
      s'.rip = 4199521 → s'.regs 6 = BitVec.ofNat 64 k → Fr s' G → s'.mem = M → Reach code s' Q) :
    Reach code s Q := by
  have h5 : s.regs 5 = G 5 := hG 5 (by decide) (by decide) (by decide) (by decide)
  -- sub rsi, 1
  refine go _ (by rw [hrip]; rfl) (st_subI 6 _ _ s) ?_
  rintro s1 ⟨r1, g1, m1⟩
  have e6 : s1.regs 6 = BitVec.ofNat 64 k := by rw [g1, if_pos rfl, hsi]; exact sub1 k hk
  -- the first limb's address and load
  refine go _ (by rw [show s1.rip = 4199528 by omega]; rfl) (st_movRR 0 6 _ s1) ?_
  rintro s2 ⟨r2, g2, m2⟩
  refine go _ (by rw [show s2.rip = 4199531 by omega]; rfl) (st_shiftI .shl 0 3 _ s2 (by decide)) ?_
  rintro s3 ⟨r3, g3, m3⟩
  have e0 : s3.regs 0 = BitVec.ofNat 64 (8 * k) := by
    rw [g3, if_pos rfl, g2, if_pos rfl, e6]; exact shl3 k hk
  have e35 : s3.regs 5 = G 5 := by
    rw [g3, if_neg (by decide), g2, if_neg (by decide), g1, if_neg (by decide), h5]
  have m3' : s3.mem = M := by rw [m3, m2, m1, hM]
  refine go _ (by rw [show s3.rip = 4199535 by omega]; rfl) (st_addRM 0 5 _ _ s3) ?_
  rintro s4 ⟨r4, g4, m4, f4⟩
  have hc4 : s4.cf = false := by rw [f4, e0, m3', e35, ha]; exact nocarry a k hk hav
  have e40 : (s4.regs 0).toNat = a.toNat + 8 * k := by
    rw [g4, if_pos rfl, e0, m3', e35, ha]; exact addr a k hk hav
  refine go _ (by rw [show s4.rip = 4199542 by omega]; rfl) (st_jcc .b _ _ s4) ?_
  rintro s5 ⟨r5, g5, m5⟩
  have q5 : s5.rip = 4199548 := by
    rw [r5, show X86.cond s4 .b = false from hc4]; simp only [Bool.false_eq_true, ite_false]; omega
  refine go _ (by rw [q5]; rfl) (st_load 3 0 _ _ s5) ?_
  rintro s6 ⟨r6, g6, m6⟩
  have eX : s6.regs 3 = M.read64 (a.toNat + 8 * k) := by
    rw [g6, if_pos rfl, BitVec.add_zero, g5, e40, m5, m4, m3']
  -- the second limb's address and load
  refine go _ (by rw [show s6.rip = 4199551 by omega]; rfl) (st_movRR 0 6 _ s6) ?_
  rintro s7 ⟨r7, g7, m7⟩
  refine go _ (by rw [show s7.rip = 4199554 by omega]; rfl) (st_shiftI .shl 0 3 _ s7 (by decide)) ?_
  rintro s8 ⟨r8, g8, m8⟩
  have e60 : s6.regs 6 = BitVec.ofNat 64 k := by
    rw [g6, if_neg (by decide), g5, g4, if_neg (by decide), g3, if_neg (by decide), g2, if_neg (by decide), e6]
  have e0' : s8.regs 0 = BitVec.ofNat 64 (8 * k) := by
    rw [g8, if_pos rfl, g7, if_pos rfl, e60]; exact shl3 k hk
  have e85 : s8.regs 5 = G 5 := by
    rw [g8, if_neg (by decide), g7, if_neg (by decide), g6, if_neg (by decide), g5, g4, if_neg (by decide), e35]
  have m8' : s8.mem = M := by rw [m8, m7, m6, m5, m4, m3']
  refine go _ (by rw [show s8.rip = 4199558 by omega]; rfl) (st_addRM 0 5 _ _ s8) ?_
  rintro s9 ⟨r9, g9, m9, f9⟩
  have hc9 : s9.cf = false := by rw [f9, e0', m8', e85, hb]; exact nocarry b k hk hbv
  have e90 : (s9.regs 0).toNat = b.toNat + 8 * k := by
    rw [g9, if_pos rfl, e0', m8', e85, hb]; exact addr b k hk hbv
  refine go _ (by rw [show s9.rip = 4199565 by omega]; rfl) (st_jcc .b _ _ s9) ?_
  rintro s10 ⟨r10, g10, m10⟩
  have q10 : s10.rip = 4199571 := by
    rw [r10, show X86.cond s9 .b = false from hc9]; simp only [Bool.false_eq_true, ite_false]; omega
  refine go _ (by rw [q10]; rfl) (st_load 7 0 _ _ s10) ?_
  rintro s11 ⟨r11, g11, m11⟩
  have eY : s11.regs 7 = M.read64 (b.toNat + 8 * k) := by
    rw [g11, if_pos rfl, BitVec.add_zero, g10, e90, m10, m9, m8']
  have eX' : s11.regs 3 = M.read64 (a.toNat + 8 * k) := by
    rw [g11, if_neg (by decide), g10, g9, if_neg (by decide), g8, if_neg (by decide), g7, if_neg (by decide), eX]
  have e116 : s11.regs 6 = BitVec.ofNat 64 k := by
    rw [g11, if_neg (by decide), g10, g9, if_neg (by decide), g8, if_neg (by decide), g7, if_neg (by decide), e60]
  have fr11 : Fr s11 G := by
    intro r h0 h3 h6 h7
    rw [g11, if_neg h7, g10, g9, if_neg h0, g8, if_neg h0, g7, if_neg h0, g6, if_neg h3, g5, g4, if_neg h0, g3,
      if_neg h0, g2, if_neg h0, g1, if_neg h6]
    exact hG r h0 h3 h6 h7
  have m11' : s11.mem = M := by rw [m11, m10, m9, m8']
  -- cmp rbx, rdi; jae
  refine go _ (by rw [show s11.rip = 4199574 by omega]; rfl) (st_cmpRz 3 7 _ s11) ?_
  rintro s12 ⟨r12, g12, m12, f12, z12⟩
  rw [eX', eY] at f12 z12
  refine go _ (by rw [show s12.rip = 4199577 by omega]; rfl) (st_jcc .ae _ _ s12) ?_
  rintro s13 ⟨r13, g13, m13⟩
  have fr13 : Fr s13 G := by intro r h0 h3 h6 h7; rw [g13, g12]; exact fr11 r h0 h3 h6 h7
  have m13' : s13.mem = M := by rw [m13, m12, m11']
  by_cases hlt : (M.read64 (a.toNat + 8 * k)).toNat < (M.read64 (b.toNat + 8 * k)).toNat
  · -- below: return 1
    have q13 : s13.rip = 4199583 := by
      rw [r13]; simp only [X86.cond, f12, hlt, decide_true, Bool.not_true, Bool.false_eq_true, ite_false]; omega
    refine go _ (by rw [q13]; rfl) (st_movImm 0 _ _ s13) ?_
    rintro s14 ⟨r14, g14, m14⟩
    refine go _ (by rw [show s14.rip = 4199588 by omega]; rfl) (st_jmp _ _ s14) ?_
    rintro s15 ⟨r15, g15, m15⟩
    refine kret (Or.inl (fun h => by rw [h] at hlt; omega)) s15 ?_ ?_ ?_ ?_
    · rw [r15, r14, q13]; rfl
    · rw [g15, g14, if_pos rfl]; simp only [cmpv, hlt, ite_true]
    · intro r h0 h3 h6 h7; rw [g15, g14, if_neg h0]; exact fr13 r h0 h3 h6 h7
    · rw [m15, m14, m13']
  · have q13 : s13.rip = 4199593 := by
      rw [r13]; simp only [X86.cond, f12, hlt, decide_false, Bool.not_false, ite_true, jumpTo]; omega
    refine go _ (by rw [q13]; rfl) (st_cmpRz 3 7 _ s13) ?_
    rintro s14 ⟨r14, g14, m14, f14, z14⟩
    have e3 : s13.regs 3 = M.read64 (a.toNat + 8 * k) := by rw [g13, g12, eX']
    have e7 : s13.regs 7 = M.read64 (b.toNat + 8 * k) := by rw [g13, g12, eY]
    rw [e3, e7] at f14 z14
    refine go _ (by rw [show s14.rip = 4199596 by omega]; rfl) (st_jcc .be _ _ s14) ?_
    rintro s15 ⟨r15, g15, m15⟩
    have fr15 : Fr s15 G := by intro r h0 h3 h6 h7; rw [g15, g14]; exact fr13 r h0 h3 h6 h7
    have m15' : s15.mem = M := by rw [m15, m14, m13']
    by_cases heq : M.read64 (a.toNat + 8 * k) = M.read64 (b.toNat + 8 * k)
    · -- equal: on to the next limb, or the loop's end
      have q15 : s15.rip = 4199612 := by
        rw [r15]; simp [X86.cond, f14, z14, heq, jumpTo]; omega
      refine go _ (by rw [q15]; rfl) (st_cmpIz 6 _ _ s15) ?_
      rintro s16 ⟨r16, g16, m16, f16, z16⟩
      have e6' : s15.regs 6 = BitVec.ofNat 64 k := by rw [g15, g14, g13, g12, e116]
      rw [e6'] at f16 z16
      refine go _ (by rw [show s16.rip = 4199619 by omega]; rfl) (st_jcc .a _ _ s16) ?_
      rintro s17 ⟨r17, g17, m17⟩
      have fr17 : Fr s17 G := by intro r h0 h3 h6 h7; rw [g17, g16]; exact fr15 r h0 h3 h6 h7
      have m17' : s17.mem = M := by rw [m17, m16, m15']
      by_cases hk0 : k = 0
      · subst hk0
        have q17 : s17.rip = 4199625 := by
          rw [r17]; simp only [X86.cond, f16, z16]; simp; omega
        refine go _ (by rw [q17]; rfl) (st_movImm 0 _ _ s17) ?_
        rintro s18 ⟨r18, g18, m18⟩
        refine go _ (by rw [show s18.rip = 4199630 by omega]; rfl) (st_jmp _ _ s18) ?_
        rintro s19 ⟨r19, g19, m19⟩
        refine kret (Or.inr rfl) s19 ?_ ?_ ?_ ?_
        · rw [r19, r18, q17]; rfl
        · rw [g19, g18, if_pos rfl]; simp only [cmpv, hlt, ite_false]
        · intro r h0 h3 h6 h7; rw [g19, g18, if_neg h0]; exact fr17 r h0 h3 h6 h7
        · rw [m19, m18, m17']
      · have q17 : s17.rip = 4199521 := by
          rw [r17]
          have hz : decide (BitVec.ofNat 64 k - 0x0000000000000000#64 = 0) = false := decide_eq_false (ofNat_ne k hk hk0)
          simp only [X86.cond, f16, z16, hz, Bool.not_false, Bool.and_true, jumpTo]
          simp only [BitVec.toNat_ofNat]
          simp; omega
        refine knext heq hk0 s17 q17 ?_ fr17 m17'
        rw [g17, g16, e6']
    · -- above: return 0
      have q15 : s15.rip = 4199602 := by
        have hz : decide (M.read64 (a.toNat + 8 * k) - M.read64 (b.toNat + 8 * k) = 0) = false := by
          apply decide_eq_false; intro h; exact heq (by bv_omega)
        rw [r15]; simp only [X86.cond, f14, z14, hlt, hz, decide_false, Bool.or_false, Bool.false_eq_true,
          ite_false]; omega
      refine go _ (by rw [q15]; rfl) (st_movImm 0 _ _ s15) ?_
      rintro s16 ⟨r16, g16, m16⟩
      refine go _ (by rw [show s16.rip = 4199607 by omega]; rfl) (st_jmp _ _ s16) ?_
      rintro s17 ⟨r17, g17, m17⟩
      refine kret (Or.inl heq) s17 ?_ ?_ ?_ ?_
      · rw [r17, r16, q15]; rfl
      · rw [g17, g16, if_pos rfl]; simp only [cmpv, hlt, ite_false]
      · intro r h0 h3 h6 h7; rw [g17, g16, if_neg h0]; exact fr15 r h0 h3 h6 h7
      · rw [m17, m16, m15']

/-! ## The source -/

def ltFn : Fn :=
  { name := "w_lt_s",
    params := ["a", "b"],
    body := [Tl0.Stmt.decl "k" (Tl0.Expr.num 0x0000000000000004#64),
             Tl0.Stmt.while
               (Tl0.Expr.bin (Tl0.BinOp.gt) (Tl0.Expr.var "k") (Tl0.Expr.num 0x0000000000000000#64))
               4
               [Tl0.Stmt.assign
                  "k"
                  (Tl0.Expr.bin (Tl0.BinOp.sub) (Tl0.Expr.var "k") (Tl0.Expr.num 0x0000000000000001#64)),
                Tl0.Stmt.decl
                  "x"
                  (Tl0.Expr.intr
                    (Tl0.Intr.load64)
                    [Tl0.Expr.bin
                       (Tl0.BinOp.add)
                       (Tl0.Expr.var "a")
                       (Tl0.Expr.bin (Tl0.BinOp.mul) (Tl0.Expr.num 0x0000000000000008#64) (Tl0.Expr.var "k"))]),
                Tl0.Stmt.decl
                  "y"
                  (Tl0.Expr.intr
                    (Tl0.Intr.load64)
                    [Tl0.Expr.bin
                       (Tl0.BinOp.add)
                       (Tl0.Expr.var "b")
                       (Tl0.Expr.bin (Tl0.BinOp.mul) (Tl0.Expr.num 0x0000000000000008#64) (Tl0.Expr.var "k"))]),
                Tl0.Stmt.ite
                  (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "x") (Tl0.Expr.var "y"))
                  [Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000001#64))]
                  [],
                Tl0.Stmt.ite
                  (Tl0.Expr.bin (Tl0.BinOp.gt) (Tl0.Expr.var "x") (Tl0.Expr.var "y"))
                  [Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000000#64))]
                  []],
             Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000000#64))] }

def prog : Program := { globals := [], fns := [ltFn] }

def E1 : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

theorem scope_ite (n : Nat) (c : Prop) [Decidable c] (a b : R Flow) :
    R.scope n (if c then a else b) = if c then R.scope n a else R.scope n b := by split <;> rfl

theorem fn_lt : E1.fn? "w_lt_s" = some ltFn := rfl

theorem valid_arena {E : Env} {s s' : State} (h : s'.arenaCur = s.arenaCur) (x n : Nat) :
    E.valid s' x n = E.valid s x n := by simp [Env.valid, h]

theorem valid_sub {E : Env} {s : State} {a n b m : Nat} (h : E.valid s a n = true) (h1 : a ≤ b)
    (h2 : b + m ≤ a + n) : E.valid s b m = true := by
  unfold Env.valid at h ⊢
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, bne_iff_ne, ne_eq] at h ⊢
  omega

theorem lt4_3 (X Y : Nat → Word) (h3 : X 3 ≠ Y 3) : lt4 X Y = cmpv (X 3) (Y 3) := by
  unfold lt4; simp [h3]
theorem lt4_2 (X Y : Nat → Word) (h3 : X 3 = Y 3) (h2 : X 2 ≠ Y 2) : lt4 X Y = cmpv (X 2) (Y 2) := by
  unfold lt4; simp [h3, h2]
theorem lt4_1 (X Y : Nat → Word) (h3 : X 3 = Y 3) (h2 : X 2 = Y 2) (h1 : X 1 ≠ Y 1) :
    lt4 X Y = cmpv (X 1) (Y 1) := by
  unfold lt4; simp [h3, h2, h1]
theorem lt4_0 (X Y : Nat → Word) (h3 : X 3 = Y 3) (h2 : X 2 = Y 2) (h1 : X 1 = Y 1) :
    lt4 X Y = cmpv (X 0) (Y 0) := by
  unfold lt4; simp [h3, h2, h1]

set_option maxHeartbeats 16000000 in
theorem src (s : State) (a b : Word) (hd : s.depth + 1 ≤ maxDepth)
    (hav : a.toNat + 32 < 18446744073709551616) (hbv : b.toNat + 32 < 18446744073709551616)
    (hva : E1.valid s a.toNat 32 = true) (hvb : E1.valid s b.toNat 32 = true) :
    callFn E1 60 "w_lt_s" [a, b] s =
      .ok (lt4 (fun k => s.mem.read64 (a.toNat + 8 * k)) (fun k => s.mem.read64 (b.toNat + 8 * k))) s := by
  have hd' : ¬ s.depth + 1 > maxDepth := by omega
  have va : ∀ k, k < 4 → ∀ s' : State, s'.arenaCur = s.arenaCur → E1.valid s' (a.toNat + 8 * k) 8 = true :=
    fun k hk s' h => by rw [valid_arena h]; exact valid_sub hva (by omega) (by omega)
  have vb : ∀ k, k < 4 → ∀ s' : State, s'.arenaCur = s.arenaCur → E1.valid s' (b.toNat + 8 * k) 8 = true :=
    fun k hk s' h => by rw [valid_arena h]; exact valid_sub hvb (by omega) (by omega)
  have va3 := va 3 (by decide); have va2 := va 2 (by decide); have va1 := va 1 (by decide)
  have va0 := va 0 (by decide)
  have vb3 := vb 3 (by decide); have vb2 := vb 2 (by decide); have vb1 := vb 1 (by decide)
  have vb0 := vb 0 (by decide)
  simp only [Nat.reduceMul, Nat.mul_zero, Nat.add_zero] at va3 va2 va1 va0 vb3 vb2 vb1 vb0
  have la3 : a.toNat + 24 < 18446744073709551616 := by omega
  have la2 : a.toNat + 16 < 18446744073709551616 := by omega
  have la1 : a.toNat + 8 < 18446744073709551616 := by omega
  have lb3 : b.toNat + 24 < 18446744073709551616 := by omega
  have lb2 : b.toNat + 16 < 18446744073709551616 := by omega
  have lb1 : b.toNat + 8 < 18446744073709551616 := by omega
  simp [callFn, fn_lt, ltFn, execStmts, execStmt, execWhile, evalExpr, evalArgs, intrinsic, lookupLocal,
    setLocal, binop, bool, scope_ok, leave_ok, Flow.value, hd', bind_ite, leave_ite, scope_ite, va3, va2, va1, va0, vb3, vb2,
    vb1, vb0, la3, la2, la1, lb3, lb2, lb1, Nat.mod_eq_of_lt la3, Nat.mod_eq_of_lt la2, Nat.mod_eq_of_lt la1,
    Nat.mod_eq_of_lt lb3, Nat.mod_eq_of_lt lb2, Nat.mod_eq_of_lt lb1]
  simp only [lt4, cmpv, Nat.reduceMul, Nat.mul_zero, Nat.add_zero]
  repeat' split
  all_goals clear va vb va3 va2 va1 va0 vb3 vb2 vb1 vb0 hva hvb
  all_goals first | rfl | (exfalso; omega) | (exfalso; bv_omega)

set_option maxHeartbeats 16000000 in
theorem run (ms : MState) (sp ra : Nat) (a b : Word)
    (hrip : ms.rip = 4199471) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 72 ≤ sp) (hsp2 : sp + 24 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (hxa : ms.regs rcx = a) (hxb : ms.regs rax = b)
    (hav : a.toNat + 32 < 18446744073709551616) (hbv : b.toNat + 32 < 18446744073709551616)
    (hda : a.toNat + 32 ≤ sp - 72 ∨ sp + 24 ≤ a.toNat) (hdb : b.toNat + 32 ≤ sp - 72 ∨ sp + 24 ≤ b.toNat) :
    Reach code ms (fun ms' => ms'.rip = ra ∧
      ms'.regs rax = lt4 (fun k => ms.mem.read64 (a.toNat + 8 * k)) (fun k => ms.mem.read64 (b.toNat + 8 * k)) ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, r ≠ rax → r ≠ rcx → r ≠ rsi → r ≠ rdi → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 72 ≤ y ∧ y < sp) → ms'.mem y = ms.mem y) := by
  have hA : (ms.regs rsp - 8).toNat = sp - 8 := by rw [hsp]; bv_omega
  have h28 : (ms.regs rsp - 8 + 0xffffffffffffffd8#64).toNat = sp - 48 := by rw [hsp]; bv_omega
  have h38 : (ms.regs rsp - 8 + 0xffffffffffffffc8#64).toNat = sp - 64 := by rw [hsp]; bv_omega
  have h30 : (ms.regs rsp - 8 + 0xffffffffffffffd0#64).toNat = sp - 56 := by rw [hsp]; bv_omega
  have hspN : (ms.regs rsp).toNat = sp := by rw [hsp]; bv_omega
  -- the prologue
  refine go _ (by rw [hrip]; rfl) (st_push 5 _ ms) ?_
  rintro s1 ⟨r1, g1, m1⟩
  refine go _ (by rw [show s1.rip = 4199472 by omega]; rfl) (st_movRR 5 4 _ s1) ?_
  rintro s2 ⟨r2, g2, m2⟩
  refine go _ (by rw [show s2.rip = 4199475 by omega]; rfl) (st_subI 4 _ _ s2) ?_
  rintro s3 ⟨r3, g3, m3⟩
  have k5 : s3.regs 5 = ms.regs rsp - 8 := by
    rw [g3, if_neg (by decide), g2, if_pos rfl, g1, if_pos rfl]
  have kreg : ∀ r, r ≠ 4 → r ≠ 5 → s3.regs r = ms.regs r := by
    intro r h4 h5; rw [g3, if_neg h4, g2, if_neg h5, g1, if_neg h4]
  refine go _ (by rw [show s3.rip = 4199482 by omega]; rfl) (st_store 5 _ 3 _ s3) ?_
  rintro s4 ⟨r4, g4, m4⟩
  refine go _ (by rw [show s4.rip = 4199489 by omega]; rfl) (st_store 5 _ 0 _ s4) ?_
  rintro s5 ⟨r5, g5, m5⟩
  refine go _ (by rw [show s5.rip = 4199496 by omega]; rfl) (st_store 5 _ 1 _ s5) ?_
  rintro s6 ⟨r6, g6, m6⟩
  refine go _ (by rw [show s6.rip = 4199503 by omega]; rfl) (st_movImm 6 _ _ s6) ?_
  rintro s7 ⟨r7, g7, m7⟩
  refine go _ (by rw [show s7.rip = 4199508 by omega]; rfl) (st_cmpIz 6 _ _ s7) ?_
  rintro s8 ⟨r8, g8, m8, f8, z8⟩
  refine go _ (by rw [show s8.rip = 4199515 by omega]; rfl) (st_jcc .be _ _ s8) ?_
  rintro s9 ⟨r9, g9, m9⟩
  have e76 : s7.regs 6 = 0x0000000000000004#64 := by rw [g7, if_pos rfl]
  have q9 : s9.rip = 4199521 := by
    rw [r9]; simp only [X86.cond, f8, z8, g7]; simp; omega
  -- the frame the loop keeps
  let M : Mem := (((ms.mem.write64 (sp - 8) (ms.regs rbp)).write64 (sp - 48) (ms.regs rbx)).write64 (sp - 64) b).write64
    (sp - 56) a
  have hM : s9.mem = M := by
    rw [m9, m8, m7, m6, g5, g4, m5, g4, m4, m3, m2, m1, hA, k5, h28, h38, h30, kreg 3 (by decide) (by decide),
      kreg 0 (by decide) (by decide), kreg 1 (by decide) (by decide), hxa, hxb]
  have G5 : s9.regs 5 = ms.regs rsp - 8 := by
    rw [g9, g8, g7, if_neg (by decide), g6, g5, g4, k5]
  have Gr : ∀ r, r ≠ 4 → r ≠ 5 → r ≠ 6 → s9.regs r = ms.regs r := by
    intro r h4 h5 h6; rw [g9, g8, g7, if_neg h6, g6, g5, g4, kreg r h4 h5]
  have ha9 : M.read64 (s9.regs 5 + 0xffffffffffffffd0#64).toNat = a := by
    rw [G5, h30]; exact Mem.read64_write64_same _ _ _
  have hb9 : M.read64 (s9.regs 5 + 0xffffffffffffffc8#64).toNat = b := by
    rw [G5, h38, rd_far _ _ _ _ (by omega)]; exact Mem.read64_write64_same _ _ _
  have hXM : ∀ k, k < 4 → M.read64 (a.toNat + 8 * k) = ms.mem.read64 (a.toNat + 8 * k) := by
    intro k hk
    rw [rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega)]
  have hYM : ∀ k, k < 4 → M.read64 (b.toNat + 8 * k) = ms.mem.read64 (b.toNat + 8 * k) := by
    intro k hk
    rw [rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega)]
  -- the epilogue, from any of the returns
  have epi : ∀ t : MState, t.rip = 4199640 → Fr t s9.regs → t.mem = M →
      t.regs 0 = lt4 (fun k => ms.mem.read64 (a.toNat + 8 * k)) (fun k => ms.mem.read64 (b.toNat + 8 * k)) →
      Reach code t (fun ms' => ms'.rip = ra ∧
        ms'.regs rax = lt4 (fun k => ms.mem.read64 (a.toNat + 8 * k)) (fun k => ms.mem.read64 (b.toNat + 8 * k)) ∧
        ms'.regs rsp = ms.regs rsp + 8 ∧
        (∀ r, r ≠ rax → r ≠ rcx → r ≠ rsi → r ≠ rdi → r ≠ rsp → ms'.regs r = ms.regs r) ∧
        ∀ y, ¬ (sp - 72 ≤ y ∧ y < sp) → ms'.mem y = ms.mem y) := by
    intro t ht hfr htm hv
    have t5 : t.regs 5 = ms.regs rsp - 8 := by
      rw [hfr 5 (by decide) (by decide) (by decide) (by decide), G5]
    refine go _ (by rw [ht]; rfl) (st_load 3 5 _ _ t) ?_
    rintro e1 ⟨u1, f1, l1⟩
    refine go _ (by rw [show e1.rip = 4199647 by omega]; rfl) (st_movRR 4 5 _ e1) ?_
    rintro e2 ⟨u2, f2, l2⟩
    refine go _ (by rw [show e2.rip = 4199650 by omega]; rfl) (st_pop 5 _ e2) ?_
    rintro e3 ⟨u3, f3, l3⟩
    refine go _ (by rw [show e3.rip = 4199651 by omega]; rfl) (st_ret _ e3) ?_
    rintro e4 ⟨u4, f4, l4⟩
    have e2sp : e2.regs rsp = ms.regs rsp - 8 := by
      rw [f2, if_pos rfl, f1, if_neg (by decide), t5]
    have e3sp : e3.regs rsp = ms.regs rsp := by
      rw [f3, if_neg (by decide), if_pos rfl, e2sp, BitVec.sub_add_cancel]
    have e3m : e3.mem = M := by rw [l3, l2, l1, htm]
    have rbx' : e1.regs 3 = ms.regs rbx := by
      rw [f1, if_pos rfl, htm, t5, h28, rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega)]
      exact Mem.read64_write64_same _ _ _
    have rbp' : e3.regs 5 = ms.regs rbp := by
      rw [f3, if_pos rfl, l2, l1, htm, e2sp, hA, rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega),
        rd_far _ _ _ _ (by omega)]
      exact Mem.read64_write64_same _ _ _
    apply run_done
    refine ⟨?_, ?_, ?_, ?_, ?_⟩
    · rw [u4, e3sp, hspN, e3m, rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega),
        rd_far _ _ _ _ (by omega), hra, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hra2]
    · rw [f4, if_neg (by decide), f3, if_neg (by decide), if_neg (by decide), f2, if_neg (by decide), f1,
        if_neg (by decide), hv]
    · rw [f4, if_pos rfl, e3sp]
    · intro r h0 h1 h6 h7 h4
      simp only [rax, rcx, rsi, rdi, rsp] at h0 h1 h6 h7 h4
      rw [f4, if_neg h4]
      by_cases h5 : r = 5
      · subst h5; exact rbp'
      · rw [f3, if_neg h5, if_neg h4, f2, if_neg h4]
        by_cases h3 : r = 3
        · subst h3; exact rbx'
        · rw [f1, if_neg h3, hfr r h0 h3 h6 h7, Gr r h4 h5 h6]
    · intro y hy
      rw [l4, e3m]; simp only [M]
      rw [w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega)]
  -- the loop: four iterations at most
  have fr9 : Fr s9 s9.regs := fun _ _ _ _ _ => rfl
  refine iter M s9.regs a b 3 (by decide) s9 q9 (by rw [g9, g8, e76]) hM fr9 ha9 hb9 hav hbv ?_ ?_
  · intro hne t ht hv hfr hm
    refine epi t ht hfr hm ?_
    rw [hv, hXM 3 (by decide), hYM 3 (by decide)]
    rw [hXM 3 (by decide), hYM 3 (by decide)] at hne
    exact (lt4_3 (fun k => ms.mem.read64 (a.toNat + 8 * k)) (fun k => ms.mem.read64 (b.toNat + 8 * k)) (hne.resolve_right (by decide))).symm
  intro e3 _ t1 ht1 hs1 hfr1 hm1
  rw [hXM 3 (by decide), hYM 3 (by decide)] at e3
  refine iter M s9.regs a b 2 (by decide) t1 ht1 hs1 hm1 hfr1 ha9 hb9 hav hbv ?_ ?_
  · intro hne t ht hv hfr hm
    refine epi t ht hfr hm ?_
    rw [hv, hXM 2 (by decide), hYM 2 (by decide)]
    rw [hXM 2 (by decide), hYM 2 (by decide)] at hne
    exact (lt4_2 (fun k => ms.mem.read64 (a.toNat + 8 * k)) (fun k => ms.mem.read64 (b.toNat + 8 * k)) e3 (hne.resolve_right (by decide))).symm
  intro e2 _ t2 ht2 hs2 hfr2 hm2
  rw [hXM 2 (by decide), hYM 2 (by decide)] at e2
  refine iter M s9.regs a b 1 (by decide) t2 ht2 hs2 hm2 hfr2 ha9 hb9 hav hbv ?_ ?_
  · intro hne t ht hv hfr hm
    refine epi t ht hfr hm ?_
    rw [hv, hXM 1 (by decide), hYM 1 (by decide)]
    rw [hXM 1 (by decide), hYM 1 (by decide)] at hne
    exact (lt4_1 (fun k => ms.mem.read64 (a.toNat + 8 * k)) (fun k => ms.mem.read64 (b.toNat + 8 * k)) e3 e2 (hne.resolve_right (by decide))).symm
  intro e1 _ t3 ht3 hs3 hfr3 hm3
  rw [hXM 1 (by decide), hYM 1 (by decide)] at e1
  refine iter M s9.regs a b 0 (by decide) t3 ht3 hs3 hm3 hfr3 ha9 hb9 hav hbv ?_ ?_
  · intro _ t ht hv hfr hm
    refine epi t ht hfr hm ?_
    rw [hv, hXM 0 (by decide), hYM 0 (by decide)]
    exact (lt4_0 (fun k => ms.mem.read64 (a.toNat + 8 * k)) (fun k => ms.mem.read64 (b.toNat + 8 * k)) e3 e2 e1).symm
  · intro _ h; exact absurd rfl h

set_option maxHeartbeats 4000000 in
/-- tl0c's code for w_lt_s refines its semantics (the generated obligation). -/
theorem refines : Gen.w_lt_s.obligation E1 := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, hspan⟩ := hpre
  match vs, hlen with
  | [a, b], _ =>
  have hA := hspan (0, 32) (by simp) (by simp)
  have hB := hspan (1, 32) (by simp) (by simp)
  simp only [List.getElem_cons_zero, List.getElem_cons_succ, Nat.reducePow] at hA hB
  have hsrc := src s a b (by omega) hA.2 hB.2 hA.1 hB.1
  refine ⟨⟨_, _, 60, hsrc⟩, ?_⟩
  intro v s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det ⟨60, hsrc⟩ hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, hdisj⟩ := hst
  have hda := hdisj _ _ hA.1
  have hdb := hdisj _ _ hB.1
  simp only [hspN, List.length_cons, List.length_nil, Disjoint] at hK hhi hret hda hdb ⊢
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := by
    apply BitVec.eq_of_toNat_eq; rw [BitVec.toNat_ofNat, hspN]; omega
  have h0 := hargs
  simp only [Args, List.length_cons, List.length_nil] at h0
  rw [if_pos (by omega)] at h0
  have hxa : ms.regs rcx = a := by have := h0 0 (by simp); simp [argReg] at this; exact this
  have hxb : ms.regs rax = b := by have := h0 1 (by simp); simp [argReg] at this; exact this
  have hrip : ms.rip = 4199471 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq, Gen.w_lt_s.seg] at hstart
    exact hstart.symm
  obtain ⟨n, ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra a b hrip hsp (by omega) (by omega) hra2 hret hxa hxb hA.2 hB.2 (by omega) (by omega)
  refine ⟨n, ms', hex, hrip', by rw [hrax, hmem], hrsp, ?_, ?_⟩
  · intro r hs h4
    exact hregs r (fun h => hs (by simp [scratch, h])) (fun h => hs (by simp [scratch, h]))
      (fun h => hs (by simp [scratch, h])) (fun h => hs (by simp [scratch, h])) h4
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hmem]

/-! The obligation's environment holds the generated file's source text, as the parser reads it. -/
#guard (match Parse.program Gen.w_lt_s.source with
  | .ok p => p.fns == prog.fns
  | .error _ => false)

end Tl0.X86.Cmp

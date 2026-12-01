/-
  tl0c's x86-64 code for exec/word.tl's w_add_c_s (d = a + b mod 2^256,
  the carry out) refines its tl0 semantics: Tl0.X86.Gen.w_add_c_s.obligation
  (scripts/tl0tv.sh --lean with CALLS=w_store4_s DEPTH=2: its code and the
  w_store4_s it calls), proved for the program of Tl0/WordAddAst.lean.

  The source (src): the call ends normally, returns the carry and stores
  the four limbs (sumL). The machine (run): the symbolic executor
  (Tl0/X86Sym.lean) runs the code from entry to the call of w_store4_s
  (97 instructions; its propositions are the eight loads outside the frame
  and the three address adds that do not carry), the callee's run
  (Tl0.X86.Word.run) is spliced in (call_store4, with Tl0/X86Call.lean),
  and the executor runs the epilogue to the return. The limbs and the carry
  the machine computes are the source's after movzx_setcc, bool_or and
  Bool.or_comm.
-/
import Tl0.X86Sym
import Tl0.X86Call
import Tl0.X86Word
import Tl0.WordAdd
import Tl0.X86Gen.w_add_c_s

namespace Tl0.X86.Add
open Tl0 Tl0.X86 Tl0.X86.Sym

def forget (f : Reg → Option Val) (r : Reg) : Reg → Option Val := fun x => if x = r then none else f x

/-- The abstract state after a call of w_store4_s whose stack arguments are at S + cc. -/
def afterStore4 (A : Abs) (cc : Int) (d l0 l1 l2 l3 : Word) (s : MState) : Abs :=
  { rip := A.rip + 5, regs := upd (forget A.regs rcx) rax (.v 0),
    slots := fun e => if e + 8 ≤ cc - 16 ∨ cc ≤ e then A.slots e else none,
    dmem := Word.stores A.dmem d.toNat l0 l1 l2 l3, cf := s.cf, zf := s.zf, sf := s.sf, of := s.of }

theorem stores_far (m : Mem) (d x : Nat) (l0 l1 l2 l3 : Word) (h : x < d ∨ d + 32 ≤ x) :
    Word.stores m d l0 l1 l2 l3 x = m x := by
  simp only [Word.stores]
  rw [w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega)]

theorem stores_congr (m m' : Mem) (d x : Nat) (l0 l1 l2 l3 : Word) (h : m x = m' x) :
    Word.stores m d l0 l1 l2 l3 x = Word.stores m' d l0 l1 l2 l3 x := by
  simp only [Word.stores]
  exact w_congr _ _ _ _ _ (w_congr _ _ _ _ _ (w_congr _ _ _ _ _ (w_congr _ _ _ _ _ h)))

theorem ofNat_addr (S : Word) (e : Int) : BitVec.ofNat 64 (addr S e) = S + BitVec.ofInt 64 e := by
  apply BitVec.eq_of_toNat_eq
  simp only [BitVec.toNat_ofNat, addr]
  exact Nat.mod_eq_of_lt (BitVec.isLt _)

set_option maxHeartbeats 1000000 in
/-- A call of w_store4_s from straight-line code, as the executor sees it. -/
theorem call_store4 {S : Word} {W U : Nat} {c : Code} (hag : Agrees c Word.code) (hF : FrameOk S W U)
    {A : Abs} {s : MState} (h : Holds S W A s) {rel : Int} (hf : fetch c A.rip = some (.call rel, 5))
    (hdst : jumpTo (A.rip + 5) rel = 4198698) (hra : A.rip + 5 < 2 ^ 64)
    {cc : Int} (hrsp : A.regs rsp = some (.fp cc)) (hwin : -(W : Int) ≤ cc - 16 ∧ cc + 40 ≤ 0)
    {d l0 l1 l2 l3 : Word} (h3 : A.slots cc = some l3) (h2 : A.slots (cc + 8) = some l2)
    (h1 : A.slots (cc + 16) = some l1) (h0 : A.slots (cc + 24) = some l0) (hd' : A.slots (cc + 32) = some d)
    (hd : d.toNat + 32 ≤ S.toNat - W ∨ S.toNat ≤ d.toNat) (hw : d.toNat + 32 < 2 ^ 64) :
    ∃ k s', exec c k s = some s' ∧ Holds S W (afterStore4 A cc d l0 l1 l2 l3 s') s' := by
  have hFW := hF
  unfold FrameOk at hFW
  have av : ∀ e : Int, -(W : Int) ≤ e → e ≤ 0 → (addr S e : Int) = S.toNat + e :=
    fun e h1 h2 => addr_val hF ⟨h1, by omega⟩
  have e8 := av (cc - 8) (by omega) (by omega)
  have e0 := av cc (by omega) (by omega)
  have e1 := av (cc + 8) (by omega) (by omega)
  have e2 := av (cc + 16) (by omega) (by omega)
  have e3 := av (cc + 24) (by omega) (by omega)
  have e4 := av (cc + 32) (by omega) (by omega)
  -- the call: the return address pushed, rip at the callee
  let sp := addr S (cc - 8)
  let s1 : MState := { push64 { s with rip := A.rip + 5 } (BitVec.ofNat 64 (A.rip + 5)) with rip := 4198698 }
  have hrs : s.regs rsp = S + BitVec.ofInt 64 cc := h.regs rsp _ hrsp
  have hs1rsp : s1.regs rsp = BitVec.ofNat 64 sp := by
    show (if rsp = rsp then s.regs rsp - 8 else s.regs rsp) = _
    rw [ite_eq_left_iff.mpr (fun h => absurd rfl h), hrs, fp_sub8, ofNat_addr]
  have hs1mem : s1.mem = s.mem.write64 sp (BitVec.ofNat 64 (A.rip + 5)) := by
    show s.mem.write64 (s.regs rsp - 8).toNat _ = _
    rw [hrs, fp_sub8]; rfl
  have hex1 : exec c 1 s = some s1 := by
    simp only [exec, h.rip, hf]
    unfold step; dsimp only; rw [hdst]
  have rd : ∀ e w, A.slots e = some w → (addr S e : Int) = S.toNat + cc + 8 * 0 + (e - cc) →
      cc ≤ e → s1.mem.read64 (addr S e) = w := by
    intro e w he hae hce
    rw [hs1mem, Mem.read64_write64_far _ _ _ _ (by omega)]
    exact (h.slots e w he).2
  obtain ⟨ms', hex, hrip', hrax, hrsp', hregs, hmem⟩ := Word.run s1 sp (A.rip + 5) d l0 l1 l2 l3 rfl hs1rsp
    (by omega) (by omega) hra
    (fun x hx => by rw [hx, hs1mem, Mem.read64_write64_same])
    (fun x hx => by
      have : sp + 8 = addr S cc := by omega
      rw [hx, this]; exact rd cc l3 h3 (by omega) (by omega))
    (fun x hx => by
      have : sp + 16 = addr S (cc + 8) := by omega
      rw [hx, this]; exact rd _ _ h2 (by omega) (by omega))
    (fun x hx => by
      have : sp + 24 = addr S (cc + 16) := by omega
      rw [hx, this]; exact rd _ _ h1 (by omega) (by omega))
    (fun x hx => by
      have : sp + 32 = addr S (cc + 24) := by omega
      rw [hx, this]; exact rd _ _ h0 (by omega) (by omega))
    (fun x hx => by
      have : sp + 40 = addr S (cc + 32) := by omega
      rw [hx, this]; exact rd _ _ hd' (by omega) (by omega))
    (by omega) hw
  obtain ⟨k, hk⟩ := exec_mono hag 26 s1 ms' hex
  refine ⟨1 + k, ms', exec_seq hex1 hk, ?_⟩
  -- the callee's memory, outside its 8-byte frame, is the stores over s1's
  have mout : ∀ x, ¬ (sp - 8 ≤ x ∧ x < sp) → x < d.toNat ∨ d.toNat + 32 ≤ x → ms'.mem x = s1.mem x := by
    intro x hx hxd
    rw [hmem x hx, stores_far _ _ _ _ _ _ _ hxd]
  refine ⟨hrip', ?_, ?_, ?_, rfl, rfl, rfl, rfl⟩
  · intro r v hv
    simp only [afterStore4, upd, forget] at hv
    by_cases hra' : r = rax
    · subst hra'
      simp only [ite_true, Option.some.injEq] at hv
      subst hv; exact hrax
    · rw [if_neg hra'] at hv
      by_cases hrc : r = rcx
      · subst hrc; simp at hv
      · rw [if_neg hrc] at hv
        by_cases hrsp2 : r = rsp
        · subst hrsp2
          rw [hrsp] at hv
          simp only [Option.some.injEq] at hv
          subst hv
          rw [hrsp', hs1rsp, ofNat_addr, Val.eval]
          rw [← fp_sub8, BitVec.sub_add_cancel]
        · rw [hregs r hra' hrc hrsp2]
          show (if r = rsp then _ else s.regs r) = _
          rw [if_neg hrsp2]
          exact h.regs r v hv
  · intro e w hs
    simp only [afterStore4] at hs
    split at hs
    · rename_i hce
      obtain ⟨hin, hr⟩ := h.slots e w hs
      refine ⟨hin, ?_⟩
      have hw' := addr_win hF hin
      simp only [inWin, decide_eq_true_eq] at hin
      have ee := av e hin.1 (by omega)
      rw [← hr]
      apply read64_congr
      intro i hi
      rw [mout _ (by omega) (by omega), hs1mem, w_far _ _ _ _ (by omega)]
    · exact absurd hs (by simp)
  · intro x hx
    simp only [afterStore4]
    rw [hmem x (by omega)]
    apply stores_congr
    rw [hs1mem, w_far _ _ _ _ (by omega)]
    exact h.dmem x hx

theorem stores_read_far (m : Mem) (d x : Nat) (l0 l1 l2 l3 : Word) (h : x + 8 ≤ d ∨ d + 32 ≤ x) :
    (Word.stores m d l0 l1 l2 l3).read64 x = m.read64 x :=
  read64_congr fun i _ => stores_far _ _ _ _ _ _ _ (by omega)

theorem movzx_setcc (x : Word) (b : Bool) : ((x &&& ~~~(0xff : Word)) ||| bool b) &&& 0xff = bool b := by
  rw [BitVec.and_or_distrib_right, BitVec.and_assoc]
  cases b <;> simp only [bool] <;> simp

theorem absRun_gen {S : Word} {W U : Nat} (hF : FrameOk S W U) (c : Code) (n : Nat) {A : Abs} {s : MState}
    (h : Holds S W A s) : ∃ R, absRun S W U c n A = R ∧
      ∀ A' ps, R = some (A', ps) → AllP ps → ∃ k s', exec c k s = some s' ∧ Holds S W A' s' :=
  ⟨_, rfl, fun A' ps hr => absRun_sound hF c n A A' s ps h hr⟩

/-! ## The source -/

/-- The sum's limbs and the carry out, as w_add_c_s computes them from its eight loads. -/
def sumL (m : Mem) (a b : Word) : Word × Word × Word × Word × Word :=
  let a0 := m.read64 a.toNat
  let a1 := m.read64 (a + 8#64).toNat
  let a2 := m.read64 (a + 16#64).toNat
  let a3 := m.read64 (a + 24#64).toNat
  let b0 := m.read64 b.toNat
  let b1 := m.read64 (b + 8#64).toNat
  let b2 := m.read64 (b + 16#64).toNat
  let b3 := m.read64 (b + 24#64).toNat
  let r0 := a0 + b0
  let c0 := bool (decide (r0.toNat < a0.toNat))
  let s1 := a1 + b1
  let r1 := s1 + c0
  let c1 := bool (decide (s1.toNat < a1.toNat)) ||| bool (decide (r1.toNat < s1.toNat))
  let s2 := a2 + b2
  let r2 := s2 + c1
  let c2 := bool (decide (s2.toNat < a2.toNat)) ||| bool (decide (r2.toNat < s2.toNat))
  let s3 := a3 + b3
  let r3 := s3 + c2
  let c3 := bool (decide (s3.toNat < a3.toNat)) ||| bool (decide (r3.toNat < s3.toNat))
  (r0, r1, r2, r3, c3)

open Tl0.Examples in
set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
/-- The source: the call ends normally, returns the carry and stores the four limbs. -/
theorem src (s : State) (d a b : Word) (hc : s.arenaCur ≠ 0)
    (ha1 : E0.arenaBase ≤ a.toNat) (ha2 : a.toNat + 32 ≤ s.arenaCur)
    (hb1 : E0.arenaBase ≤ b.toNat) (hb2 : b.toNat + 32 ≤ s.arenaCur)
    (hd1 : E0.arenaBase ≤ d.toNat) (hd2 : d.toNat + 32 ≤ s.arenaCur)
    (haw : a.toNat + 32 < 2 ^ 64) (hbw : b.toNat + 32 < 2 ^ 64) (hdw : d.toNat + 32 < 2 ^ 64)
    (hdep : s.depth + 3 ≤ maxDepth) :
    ∃ c s', EvC E0 "w_add_c_s" [d, a, b] s c s' ∧ c = (sumL s.mem a b).2.2.2.2 ∧
      s'.mem = Word.stores s.mem d.toNat (sumL s.mem a b).1 (sumL s.mem a b).2.1 (sumL s.mem a b).2.2.1
        (sumL s.mem a b).2.2.2.1 := by
  have ta8 := toNat_add_k a 8 (by omega) (by omega)
  have ta16 := toNat_add_k a 16 (by omega) (by omega)
  have ta24 := toNat_add_k a 24 (by omega) (by omega)
  have tb8 := toNat_add_k b 8 (by omega) (by omega)
  have tb16 := toNat_add_k b 16 (by omega) (by omega)
  have tb24 := toNat_add_k b 24 (by omega) (by omega)
  have td8 := toNat_add_k d 8 (by omega) (by omega)
  have td16 := toNat_add_k d 16 (by omega) (by omega)
  have td24 := toNat_add_k d 24 (by omega) (by omega)
  apply Exists.intro
  apply Exists.intro
  refine ⟨?run, ?val, ?mem⟩
  case run => ev
  case val => rfl
  case mem =>
    dsimp only
    simp only [Word.stores, td8, td16, td24]
    rfl

/-! ## The machine -/

def codeA : Code := [(4200401, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4200402, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4200405, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x00000000000000d0#64, 7),
 (4200412, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff60#64) 3, 7),
 (4200419, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff58#64) 12, 7),
 (4200426, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff50#64) 13, 7),
 (4200433, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff48#64) 14, 7),
 (4200440, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 3) 0, 3),
 (4200443, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 1, 3),
 (4200446, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff40#64) 2, 7),
 (4200453, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 6 0x0000000000000000#64), 3),
 (4200456, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 7) 0, 3),
 (4200459, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4200462, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000008#64, 6),
 (4200468, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-5931), 6),
 (4200474, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4200477, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 12) 0, 3),
 (4200480, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4200483, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000010#64, 6),
 (4200489, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-5952), 6),
 (4200495, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4200498, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 13) 0, 3),
 (4200501, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4200504, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000018#64, 6),
 (4200510, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-5973), 6),
 (4200516, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4200519, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 14) 0, 3),
 (4200522, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 3 0x0000000000000000#64), 3),
 (4200525, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffd8#64) 0, 7),
 (4200532, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 3, 3),
 (4200535, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000008#64, 6),
 (4200541, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6004), 6),
 (4200547, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4200550, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffd0#64) 0, 7),
 (4200557, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 3, 3),
 (4200560, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000010#64, 6),
 (4200566, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6029), 6),
 (4200572, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4200575, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffc8#64) 0, 7),
 (4200582, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 3, 3),
 (4200585, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000018#64, 6),
 (4200591, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6054), 6),
 (4200597, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4200600, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffc0#64) 0, 7),
 (4200607, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 7, 3),
 (4200610, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xffffffffffffffd8#64), 7),
 (4200617, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 1, 3),
 (4200620, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffb8#64) 0, 7),
 (4200627, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xffffffffffffffb8#64) 7, 7),
 (4200634, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4200637, Tl0.X86.Insn.movzx8 0 0, 3),
 (4200640, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 3) 0, 3),
 (4200643, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 12, 3),
 (4200646, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xffffffffffffffd0#64), 7),
 (4200653, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 1, 3),
 (4200656, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4200659, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 12, 3),
 (4200662, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4200665, Tl0.X86.Insn.movzx8 0 0, 3),
 (4200668, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffa0#64) 0, 7),
 (4200675, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4200678, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 3), 3),
 (4200681, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 1, 3),
 (4200684, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff98#64) 0, 7),
 (4200691, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xffffffffffffff98#64) 6, 7),
 (4200698, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4200701, Tl0.X86.Insn.movzx8 0 0, 3),
 (4200704, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.or) 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffa0#64), 7),
 (4200711, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 3) 0, 3),
 (4200714, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 13, 3),
 (4200717, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xffffffffffffffc8#64), 7),
 (4200724, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 1, 3),
 (4200727, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4200730, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 13, 3),
 (4200733, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4200736, Tl0.X86.Insn.movzx8 0 0, 3),
 (4200739, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff88#64) 0, 7),
 (4200746, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4200749, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 3), 3),
 (4200752, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 1, 3),
 (4200755, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff80#64) 0, 7),
 (4200762, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xffffffffffffff80#64) 6, 7),
 (4200769, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4200772, Tl0.X86.Insn.movzx8 0 0, 3),
 (4200775, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.or) 0 (Tl0.X86.Operand.mem 5 0xffffffffffffff88#64), 7),
 (4200782, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 3) 0, 3),
 (4200785, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 14, 3),
 (4200788, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xffffffffffffffc0#64), 7),
 (4200795, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 1, 3),
 (4200798, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4200801, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 14, 3),
 (4200804, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4200807, Tl0.X86.Insn.movzx8 0 0, 3),
 (4200810, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff70#64) 0, 7),
 (4200817, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4200820, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 3), 3),
 (4200823, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 1, 3),
 (4200826, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff68#64) 0, 7),
 (4200833, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xffffffffffffff68#64) 6, 7),
 (4200840, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4200843, Tl0.X86.Insn.movzx8 0 0, 3),
 (4200846, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.or) 0 (Tl0.X86.Operand.mem 5 0xffffffffffffff70#64), 7),
 (4200853, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 3) 0, 3),
 (4200856, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff40#64), 6),
 (4200862, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffffb8#64), 6),
 (4200868, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff98#64), 6),
 (4200874, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff80#64), 6),
 (4200880, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff68#64), 6),
 (4200886, Tl0.X86.Insn.call (-2193), 5),
 (4200891, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 4) 0x0000000000000028#64, 7),
 (4200898, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 3, 3),
 (4200901, Tl0.X86.Insn.jmp 5, 5),
 (4200906, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4200911, Tl0.X86.Insn.movRM 3 (Tl0.X86.Operand.mem 5 0xffffffffffffff60#64), 7),
 (4200918, Tl0.X86.Insn.movRM 12 (Tl0.X86.Operand.mem 5 0xffffffffffffff58#64), 7),
 (4200925, Tl0.X86.Insn.movRM 13 (Tl0.X86.Operand.mem 5 0xffffffffffffff50#64), 7),
 (4200932, Tl0.X86.Insn.movRM 14 (Tl0.X86.Operand.mem 5 0xffffffffffffff48#64), 7),
 (4200939, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4200942, Tl0.X86.Insn.pop 5, 1),
 (4200943, Tl0.X86.Insn.ret, 1)]


def code : Code := codeA ++ Word.code

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_add_c_s.seg, Gen.w_add_c_s.seg1] = some code := by decide

theorem hag : Agrees code Word.code :=
  agrees_two codeA Word.code 4200401 4200944 (inRange_of_all _ _ _ (by decide))
    (Or.inl (inRange_of_all _ _ _ (by decide)))

/-- The executor's state at entry: the arguments in rdx, rcx and rax, rsp = S. -/
def A0 (ms : MState) (a b d : Word) : Abs :=
  { rip := 4200401,
    regs := fun r => if r = rsp then some (.fp 0) else if r = 0 then some (.v b) else if r = 1 then some (.v a)
      else if r = 2 then some (.v d) else some (.v (ms.regs r)),
    slots := fun _ => none, dmem := ms.mem, cf := ms.cf, zf := ms.zf, sf := ms.sf, of := ms.of }

set_option maxRecDepth 100000 in
set_option maxHeartbeats 0 in
set_option linter.unusedSimpArgs false in
/-- The code returns the carry with the four limbs stored, rsp and the callee-saved registers back. -/
theorem run (ms : MState) (ra : Nat) (a b d : Word) (hF : FrameOk (ms.regs rsp) 272 8)
    (hr0 : ms.regs 0 = b) (hr1 : ms.regs 1 = a) (hr2 : ms.regs 2 = d) (hrip : ms.rip = 4200401)
    (hret : ms.mem.read64 (ms.regs rsp).toNat = BitVec.ofNat 64 ra) (hra : ra < 2 ^ 64)
    (ha : Disjoint a.toNat 32 ((ms.regs rsp).toNat - 272) ((ms.regs rsp).toNat + 32))
    (hb : Disjoint b.toNat 32 ((ms.regs rsp).toNat - 272) ((ms.regs rsp).toNat + 32))
    (hd : Disjoint d.toNat 32 ((ms.regs rsp).toNat - 272) ((ms.regs rsp).toNat + 32))
    (haw : a.toNat + 32 < 2 ^ 64) (hbw : b.toNat + 32 < 2 ^ 64) (hdw : d.toNat + 32 < 2 ^ 64) :
    ∃ n ms', exec code n ms = some ms' ∧
      Returned ms ms' ra (sumL ms.mem a b).2.2.2.2
        (Word.stores ms.mem d.toNat (sumL ms.mem a b).1 (sumL ms.mem a b).2.1 (sumL ms.mem a b).2.2.1
          (sumL ms.mem a b).2.2.2.1) 272 := by
  unfold Returned
  generalize hS : ms.regs rsp = S at hF ha hb hd hret ⊢
  have h0 : Holds S 272 (A0 ms a b d) ms := by
    refine ⟨hrip, ?_, fun e w h => by simp [A0] at h, fun x _ => rfl, rfl, rfl, rfl, rfl⟩
    intro r v hv
    simp only [A0] at hv
    split at hv
    · rename_i h; subst h; simp only [Option.some.injEq] at hv; subst hv; simp [Val.eval, hS]
    · split at hv
      · rename_i h; subst h; simp only [Option.some.injEq] at hv; subst hv; exact hr0
      · split at hv
        · rename_i h; subst h; simp only [Option.some.injEq] at hv; subst hv; exact hr1
        · split at hv
          · rename_i h; subst h; simp only [Option.some.injEq] at hv; subst hv; exact hr2
          · simp only [Option.some.injEq] at hv; subst hv; rfl
  have hFW := hF
  unfold FrameOk at hFW
  unfold Disjoint at ha hb hd
  have ta8 := Word.toNat_add_lt a 8 (by omega)
  have ta16 := Word.toNat_add_lt a 16 (by omega)
  have ta24 := Word.toNat_add_lt a 24 (by omega)
  have tb8 := Word.toNat_add_lt b 8 (by omega)
  have tb16 := Word.toNat_add_lt b 16 (by omega)
  have tb24 := Word.toNat_add_lt b 24 (by omega)
  -- to the call
  obtain ⟨R, hR, key⟩ := absRun_gen hF code 200 h0
  simp (config := { decide := true, maxSteps := 10000000 }) only [A0, absRun, fetch, code, codeA, Word.code, List.lookup,
    List.cons_append, List.nil_append, stops, absStep, rdV, wrV, rdFp, upd, slotSet, forget, afterStore4,
    inWin, inUp, aluA, alu, aluVal, flagState, condA, X86.cond, Val.eval, Option.bind, Option.map,
    BitVec.reduceToInt, Int.reduceAdd, Int.reduceSub, Int.reduceNeg, Nat.reduceAdd, Nat.reduceBEq, ite_true, ite_false,
    BitVec.add_zero] at hR
  subst hR
  obtain ⟨k1, s1, hx1, H1⟩ := key _ _ rfl (by
    simp only [AllP, and_true, Out, BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod, ta8, ta16, ta24, tb8, tb16, tb24,
      decide_eq_false_iff_not]
    omega)
  -- the call of w_store4_s
  obtain ⟨k2, s2, hx2, H2⟩ := call_store4 hag hF H1 rfl (by dsimp only; decide) (by dsimp only; decide) rfl
    (by decide) rfl rfl rfl rfl rfl (by omega) hdw
  -- the epilogue, to the return
  obtain ⟨R2, hR2, key2⟩ := absRun_gen hF code 10 H2
  have hj : jumpTo 4200906 5 = 4200911 := by decide
  simp (config := { decide := true, maxSteps := 10000000 }) only [hj, absRun, fetch, code, codeA, Word.code, List.lookup,
    List.cons_append, List.nil_append, stops, absStep, rdV, wrV, rdFp, upd, slotSet, forget, afterStore4,
    inWin, inUp, aluA, alu, aluVal, flagState, condA, X86.cond, Val.eval, Option.bind, Option.map,
    BitVec.reduceToInt, Int.reduceAdd, Int.reduceSub, Int.reduceNeg, Nat.reduceAdd, Nat.reduceBEq, ite_true, ite_false,
    BitVec.add_zero] at hR2
  subst hR2
  obtain ⟨k3, s3, hx3, H3⟩ := key2 _ _ rfl (by simp only [AllP])
  have e0 : addr S 0 = S.toNat := by
    have := addr_val hF (e := 0) ⟨by omega, by omega⟩
    omega
  refine ⟨k1 + (k2 + k3), s3, exec_seq hx1 (exec_seq hx2 hx3), ?_, ?_, ?_, ?_, ?_⟩
  · rw [H3.rip]
    simp only [Val.eval]
    rw [stores_read_far _ _ _ _ _ _ _ (by rw [e0]; omega), e0, hret, BitVec.toNat_ofNat]
    exact Nat.mod_eq_of_lt hra
  · rw [H3.regs rax _ rfl]
    simp only [Val.eval, sumL, movzx_setcc, Tl0.Examples.bool_or, Bool.or_comm] <;> rfl
  · rw [H3.regs rsp _ rfl]
    rfl
  · intro r hs hr
    match r with
    | ⟨0, _⟩ => exact absurd (Or.inl rfl) hs
    | ⟨1, _⟩ => exact absurd (Or.inr (Or.inl rfl)) hs
    | ⟨2, _⟩ => exact absurd (Or.inr (Or.inr (Or.inl rfl))) hs
    | ⟨3, _⟩ => exact H3.regs 3 _ rfl
    | ⟨4, _⟩ => exact absurd rfl hr
    | ⟨5, _⟩ => exact H3.regs 5 _ rfl
    | ⟨6, _⟩ => exact absurd (Or.inr (Or.inr (Or.inr (Or.inl rfl)))) hs
    | ⟨7, _⟩ => exact absurd (Or.inr (Or.inr (Or.inr (Or.inr rfl)))) hs
    | ⟨8, _⟩ => exact H3.regs 8 _ rfl
    | ⟨9, _⟩ => exact H3.regs 9 _ rfl
    | ⟨10, _⟩ => exact H3.regs 10 _ rfl
    | ⟨11, _⟩ => exact H3.regs 11 _ rfl
    | ⟨12, _⟩ => exact H3.regs 12 _ rfl
    | ⟨13, _⟩ => exact H3.regs 13 _ rfl
    | ⟨14, _⟩ => exact H3.regs 14 _ rfl
    | ⟨15, _⟩ => exact H3.regs 15 _ rfl
    | ⟨n + 16, h⟩ => exact absurd h (by omega)
  · intro x hx
    rw [H3.dmem x (by omega)]
    simp only [sumL, movzx_setcc, Tl0.Examples.bool_or, Bool.or_comm] <;> rfl

/-! ## The two meet -/

set_option maxHeartbeats 4000000 in
/-- tl0c's code for w_add_c_s, with the w_store4_s it calls, refines its semantics under @span, with a
frame of 272 bytes (its own 216, the five stack arguments, the return address and w_store4_s's 8), at call
depths that leave room for its two nested source calls (w_store4, w_store4_s): the generated obligation. -/
theorem refines : Gen.w_add_c_s.obligation Tl0.Examples.E0 := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, hspan⟩ := hpre
  match vs, hlen with
  | [d, a, b], _ =>
  have hvd := hspan (0, 32) (by simp) (by simp)
  have hva := hspan (1, 32) (by simp) (by simp)
  have hvb := hspan (2, 32) (by simp) (by simp)
  dsimp only [List.getElem_cons_zero, List.getElem_cons_succ] at hvd hva hvb
  obtain ⟨hvald, hwd⟩ := hvd
  obtain ⟨hvala, hwa⟩ := hva
  obtain ⟨hvalb, hwb⟩ := hvb
  have ad := Word.arena_of_valid s d.toNat 32 (by decide) hvald
  have aa := Word.arena_of_valid s a.toNat 32 (by decide) hvala
  have ab := Word.arena_of_valid s b.toNat 32 (by decide) hvalb
  obtain ⟨c, s', hev, hc, hm⟩ := src s d a b ad.1 aa.2.1 aa.2.2 ab.2.1 ab.2.2 ad.2.1 ad.2.2 hwa hwb hwd (by omega)
  refine ⟨⟨c, s', hev⟩, ?_⟩
  intro v s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := Word.EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨hK, hhi, hdis⟩ := hst
  simp only [List.length_cons, List.length_nil] at hhi hdis
  have hda := hdis a.toNat 32 hvala
  have hdb := hdis b.toNat 32 hvalb
  have hdd := hdis d.toNat 32 hvald
  simp only [Args, List.length_cons, List.length_nil, Nat.reduceAdd, Nat.le_refl, ite_true] at hargs
  have g0 := hargs 0 (by decide)
  have g1 := hargs 1 (by decide)
  have g2 := hargs 2 (by decide)
  simp only [argReg] at g0 g1 g2
  have hrip : ms.rip = 4200401 := (Option.some.inj hstart).symm
  obtain ⟨n, ms', hex, hR⟩ := run ms ra a b d ⟨hK, by omega⟩ g2 g1 g0 hrip hret hra2 hda hdb hdd hwa hwb hwd
  refine ⟨n, ms', hex, ?_⟩
  rw [hc, hm, ← hmem]
  exact hR

/-! The obligation's environment holds the generated file's source text: the copy the parser
reads for it (Tl0/WordAddAst.lean, whose #guard checks the reading) has it verbatim. -/
#guard (Tl0.Examples.wordAddSrc.splitOn Gen.w_add_c_s.source).length == 2

end Tl0.X86.Add

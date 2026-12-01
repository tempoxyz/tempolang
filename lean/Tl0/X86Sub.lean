/-
  tl0c's x86-64 code for exec/word.tl's w_sub_s (d = a - b mod 2^256)
  refines its tl0 semantics: Tl0.X86.Gen.w_sub_s.obligation (scripts/tl0tv.sh
  --lean with CALLS=w_store4_s DEPTH=2), proved for the program of
  Tl0/WordSubAst.lean, as Tl0/X86Add.lean proves w_add_c_s's: the symbolic
  executor to the call of w_store4_s, Tl0.X86.Word.run for the callee, the
  executor to the return. The limbs are the borrow chain's (diffL).
-/
import Tl0.X86Add
import Tl0.WordSubAst
import Tl0.X86Gen.w_sub_s

namespace Tl0.X86.Sub
open Tl0 Tl0.X86 Tl0.X86.Sym Tl0.X86.Add

/-- The program's environment (Env.ofProgram wordSub: no globals). -/
def E1 : Env := { fns := Tl0.Examples.wordSub.fns, globals := [], dataEnd := dataBase }

/-! ## The source -/

/-- The difference's limbs, as w_sub_s computes them from its eight loads. -/
def diffL (m : Mem) (a b : Word) : Word × Word × Word × Word :=
  let a0 := m.read64 a.toNat
  let a1 := m.read64 (a + 8#64).toNat
  let a2 := m.read64 (a + 16#64).toNat
  let a3 := m.read64 (a + 24#64).toNat
  let b0 := m.read64 b.toNat
  let b1 := m.read64 (b + 8#64).toNat
  let b2 := m.read64 (b + 16#64).toNat
  let b3 := m.read64 (b + 24#64).toNat
  let r0 := a0 - b0
  let w := bool (decide (a0.toNat < b0.toNat))
  let s1 := a1 - b1
  let w1 := bool (decide (a1.toNat < b1.toNat))
  let r1 := s1 - w
  let w := w1 ||| bool (decide (s1.toNat < w.toNat))
  let s2 := a2 - b2
  let w2 := bool (decide (a2.toNat < b2.toNat))
  let r2 := s2 - w
  let w := w2 ||| bool (decide (s2.toNat < w.toNat))
  let s3 := a3 - b3
  let r3 := s3 - w
  (r0, r1, r2, r3)

open Tl0.Examples in
set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
/-- The source: the call ends normally, returns 0 and stores the four limbs. -/
theorem src (s : State) (d a b : Word) (hc : s.arenaCur ≠ 0)
    (ha1 : E0.arenaBase ≤ a.toNat) (ha2 : a.toNat + 32 ≤ s.arenaCur)
    (hb1 : E0.arenaBase ≤ b.toNat) (hb2 : b.toNat + 32 ≤ s.arenaCur)
    (hd1 : E0.arenaBase ≤ d.toNat) (hd2 : d.toNat + 32 ≤ s.arenaCur)
    (haw : a.toNat + 32 < 2 ^ 64) (hbw : b.toNat + 32 < 2 ^ 64) (hdw : d.toNat + 32 < 2 ^ 64)
    (hdep : s.depth + 3 ≤ maxDepth) :
    ∃ c s', EvC E1 "w_sub_s" [d, a, b] s c s' ∧ c = 0 ∧
      s'.mem = Word.stores s.mem d.toNat (diffL s.mem a b).1 (diffL s.mem a b).2.1 (diffL s.mem a b).2.2.1
        (diffL s.mem a b).2.2.2 := by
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

def codeS : Code := [
 (4201095, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4201096, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4201099, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x00000000000000c0#64, 7),
 (4201106, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff68#64) 3, 7),
 (4201113, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff60#64) 12, 7),
 (4201120, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff58#64) 13, 7),
 (4201127, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 7) 0, 3),
 (4201130, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 1, 3),
 (4201133, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff50#64) 2, 7),
 (4201140, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 6 0x0000000000000000#64), 3),
 (4201143, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xfffffffffffffff8#64) 0, 7),
 (4201150, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4201153, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000008#64, 6),
 (4201159, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6622), 6),
 (4201165, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4201168, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xfffffffffffffff0#64) 0, 7),
 (4201175, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4201178, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000010#64, 6),
 (4201184, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6647), 6),
 (4201190, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4201193, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64) 0, 7),
 (4201200, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 6, 3),
 (4201203, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000018#64, 6),
 (4201209, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6672), 6),
 (4201215, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4201218, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffe0#64) 0, 7),
 (4201225, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000000#64), 3),
 (4201228, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 3) 0, 3),
 (4201231, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 7, 3),
 (4201234, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000008#64, 6),
 (4201240, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6703), 6),
 (4201246, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4201249, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 12) 0, 3),
 (4201252, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 7, 3),
 (4201255, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000010#64, 6),
 (4201261, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6724), 6),
 (4201267, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4201270, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 13) 0, 3),
 (4201273, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 7, 3),
 (4201276, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000018#64, 6),
 (4201282, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-6745), 6),
 (4201288, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 0 0x0000000000000000#64), 3),
 (4201291, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffc0#64) 0, 7),
 (4201298, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xfffffffffffffff8#64), 7),
 (4201305, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 3), 3),
 (4201308, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201311, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffb8#64) 0, 7),
 (4201318, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xfffffffffffffff8#64) 3, 7),
 (4201325, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4201328, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201331, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4201334, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xfffffffffffffff0#64), 7),
 (4201341, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 12), 3),
 (4201344, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201347, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffa8#64) 0, 7),
 (4201354, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xfffffffffffffff0#64) 12, 7),
 (4201361, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4201364, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201367, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffa0#64) 0, 7),
 (4201374, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffa8#64), 7),
 (4201381, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 6), 3),
 (4201384, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201387, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff98#64) 0, 7),
 (4201394, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xffffffffffffffa8#64) 6, 7),
 (4201401, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4201404, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201407, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.or) 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffa0#64), 7),
 (4201414, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4201417, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64), 7),
 (4201424, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 13), 3),
 (4201427, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201430, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff90#64) 0, 7),
 (4201437, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64) 13, 7),
 (4201444, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4201447, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201450, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff88#64) 0, 7),
 (4201457, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xffffffffffffff90#64), 7),
 (4201464, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 6), 3),
 (4201467, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201470, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff80#64) 0, 7),
 (4201477, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xffffffffffffff90#64) 6, 7),
 (4201484, Tl0.X86.Insn.setcc (Tl0.X86.Cond.b) 0, 3),
 (4201487, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201490, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.or) 0 (Tl0.X86.Operand.mem 5 0xffffffffffffff88#64), 7),
 (4201497, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4201500, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffe0#64), 7),
 (4201507, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xffffffffffffffc0#64), 7),
 (4201514, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201517, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff78#64) 0, 7),
 (4201524, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 6), 3),
 (4201527, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201530, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffff70#64) 0, 7),
 (4201537, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff50#64), 6),
 (4201543, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffffb8#64), 6),
 (4201549, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff98#64), 6),
 (4201555, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff80#64), 6),
 (4201561, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffff70#64), 6),
 (4201567, Tl0.X86.Insn.call (-2874), 5),
 (4201572, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 4) 0x0000000000000028#64, 7),
 (4201579, Tl0.X86.Insn.jmp 5, 5),
 (4201584, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4201589, Tl0.X86.Insn.movRM 3 (Tl0.X86.Operand.mem 5 0xffffffffffffff68#64), 7),
 (4201596, Tl0.X86.Insn.movRM 12 (Tl0.X86.Operand.mem 5 0xffffffffffffff60#64), 7),
 (4201603, Tl0.X86.Insn.movRM 13 (Tl0.X86.Operand.mem 5 0xffffffffffffff58#64), 7),
 (4201610, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4201613, Tl0.X86.Insn.pop 5, 1),
 (4201614, Tl0.X86.Insn.ret, 1)]

def code : Code := codeS ++ Word.code

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_sub_s.seg, Gen.w_sub_s.seg1] = some code := by decide

theorem hag : Agrees code Word.code :=
  agrees_two codeS Word.code 4201095 4201615 (inRange_of_all _ _ _ (by decide))
    (Or.inl (inRange_of_all _ _ _ (by decide)))

/-- The executor's state at entry: the arguments in rdx, rcx and rax, rsp = S. -/
def A0 (ms : MState) (a b d : Word) : Abs :=
  { rip := 4201095,
    regs := fun r => if r = rsp then some (.fp 0) else if r = 0 then some (.v b) else if r = 1 then some (.v a)
      else if r = 2 then some (.v d) else some (.v (ms.regs r)),
    slots := fun _ => none, dmem := ms.mem, cf := ms.cf, zf := ms.zf, sf := ms.sf, of := ms.of }

set_option maxRecDepth 100000 in
set_option maxHeartbeats 0 in
set_option linter.unusedSimpArgs false in
/-- The code returns 0 with the four limbs stored, rsp and the callee-saved registers back. -/
theorem run (ms : MState) (ra : Nat) (a b d : Word) (hF : FrameOk (ms.regs rsp) 256 8)
    (hr0 : ms.regs 0 = b) (hr1 : ms.regs 1 = a) (hr2 : ms.regs 2 = d) (hrip : ms.rip = 4201095)
    (hret : ms.mem.read64 (ms.regs rsp).toNat = BitVec.ofNat 64 ra) (hra : ra < 2 ^ 64)
    (ha : Disjoint a.toNat 32 ((ms.regs rsp).toNat - 256) ((ms.regs rsp).toNat + 32))
    (hb : Disjoint b.toNat 32 ((ms.regs rsp).toNat - 256) ((ms.regs rsp).toNat + 32))
    (hd : Disjoint d.toNat 32 ((ms.regs rsp).toNat - 256) ((ms.regs rsp).toNat + 32))
    (haw : a.toNat + 32 < 2 ^ 64) (hbw : b.toNat + 32 < 2 ^ 64) (hdw : d.toNat + 32 < 2 ^ 64) :
    ∃ n ms', exec code n ms = some ms' ∧
      Returned ms ms' ra 0
        (Word.stores ms.mem d.toNat (diffL ms.mem a b).1 (diffL ms.mem a b).2.1 (diffL ms.mem a b).2.2.1
          (diffL ms.mem a b).2.2.2) 256 := by
  unfold Returned
  generalize hS : ms.regs rsp = S at hF ha hb hd hret ⊢
  have h0 : Holds S 256 (A0 ms a b d) ms := by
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
  simp (config := { decide := true, maxSteps := 10000000 }) only [A0, absRun, fetch, code, codeS, Word.code, List.lookup,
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
  obtain ⟨R2, hR2, key2⟩ := absRun_gen hF code 8 H2
  have hj : jumpTo 4201584 5 = 4201589 := by decide
  simp (config := { decide := true, maxSteps := 10000000 }) only [hj, absRun, fetch, code, codeS, Word.code, List.lookup,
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
  · exact H3.regs rax _ rfl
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
    simp only [diffL, movzx_setcc, Tl0.Examples.bool_or, Bool.or_comm] <;> rfl

/-! ## The two meet -/

set_option maxHeartbeats 4000000 in
/-- tl0c's code for w_sub_s, with the w_store4_s it calls, refines its semantics under @span, with a
frame of 256 bytes (its own 200, the five stack arguments, the return address and w_store4_s's 8), at call
depths that leave room for its two nested source calls: the generated obligation. -/
theorem refines : Gen.w_sub_s.obligation E1 := by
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
  have hrip : ms.rip = 4201095 := (Option.some.inj hstart).symm
  obtain ⟨n, ms', hex, hR⟩ := run ms ra a b d ⟨hK, by omega⟩ g2 g1 g0 hrip hret hra2 hda hdb hdd hwa hwb hwd
  refine ⟨n, ms', hex, ?_⟩
  rw [hc, hm, ← hmem]
  exact hR


/-! The obligation's environment holds the generated file's source text: the copy the parser
reads for it (Tl0/WordSubAst.lean, whose #guard checks the reading) has it verbatim. -/
#guard (Tl0.Examples.wordSubSrc.splitOn Gen.w_sub_s.source).length == 2

end Tl0.X86.Sub

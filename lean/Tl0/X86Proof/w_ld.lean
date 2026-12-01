/-
  tl0c's x86-64 code for exec/word.tl's w_ld refines its tl0 semantics:
  Tl0.X86.Gen.w_ld.obligation (the statement scripts/tl0tv.sh --lean
  generated from the code tl0tv validated), for the program the parser
  reads from the generated file's source (the #guard checks it).

  The load is one SIB-addressed mov, [a + i * 8], from the arena span,
  which the stack frame does not meet.
-/
import Tl0.Parse
import Tl0.X86Tac
import Tl0.X86Gen.w_ld

set_option linter.unusedSimpArgs false

namespace Tl0.X86.Proof.w_ld
open Tl0 Tl0.X86 Tl0.X86.Tac

/-- w_ld as the parser reads Gen.w_ld.source. -/
def prog : Program :=
  { globals := [],
    fns := [{ name := "w_ld", params := ["a", "i"],
              body := [Stmt.ret (some (Expr.intr Intr.load64
                [Expr.bin BinOp.add (Expr.var "a") (Expr.bin BinOp.mul (Expr.num 0x0000000000000008#64) (Expr.var "i"))]))] }] }

/-- Its environment (Env.ofProgram prog: no globals). -/
def E : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

#guard (match Parse.program Gen.w_ld.source with
  | .ok p => p.fns == prog.fns
  | .error _ => false)

/-! ## The source: the call returns limb i of the word at a and writes nothing -/

theorem src (s : State) (a i : Word) (hc : s.arenaCur ≠ 0) (ha1 : E.arenaBase ≤ a.toNat)
    (ha2 : a.toNat + 32 ≤ s.arenaCur) (hw : a.toNat + 32 < 2 ^ 64) (hi : i.toNat < 4)
    (hdep : s.depth + 1 ≤ maxDepth) :
    ∃ v s', EvC E "w_ld" [a, i] s v s' ∧ v = s.mem.read64 (a.toNat + 8 * i.toNat) ∧ s'.mem = s.mem := by
  apply Exists.intro
  apply Exists.intro
  refine ⟨?run, ?val, ?mem⟩
  case run => x86_ev
  case val =>
    simp only [Flow.value, BitVec.toNat_add, BitVec.toNat_mul, BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod]
    congr 1
    omega
  case mem => rfl

/-! ## The machine -/

def code : Code := [(4198102, Insn.push (Operand.reg 5), 1),
 (4198103, Insn.movMR (Operand.reg 5) 4, 3),
 (4198106, Insn.aluMI AluOp.sub (Operand.reg 4) 0x0000000000000010#64, 7),
 (4198113, Insn.movMR (Operand.mem 5 (-16#64)) 0, 7),
 (4198120, Insn.movMR (Operand.mem 5 (-8#64)) 1, 7),
 (4198127, Insn.movRM 0 (Operand.mem 5 (-8#64)), 7),
 (4198134, Insn.movRM 1 (Operand.mem 5 (-16#64)), 7),
 (4198141, Insn.movRM 0 (Operand.memx 0 1 3 0x0000000000000000#64), 4),
 (4198145, Insn.jmp 5, 5),
 (4198150, Insn.movImm 0 0x0000000000000000#64, 5),
 (4198155, Insn.movMR (Operand.reg 4) 5, 3),
 (4198158, Insn.pop 5, 1),
 (4198159, Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_ld.seg] = some code := by decide

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (a i : Word)
    (hrip : ms.rip = 4198102) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 24 ≤ sp) (hsp2 : sp + 24 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (ha : ms.regs rcx = a) (hi' : ms.regs rax = i)
    (hi : i.toNat < 4) (hw : a.toNat + 32 < 2 ^ 64) (hd : a.toNat + 32 ≤ sp - 24 ∨ sp + 24 ≤ a.toNat) :
    ∃ ms', exec code 12 ms = some ms' ∧ ms'.rip = ra ∧
      ms'.regs rax = ms.mem.read64 (a.toNat + 8 * i.toNat) ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, ¬ scratch r → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 24 ≤ y ∧ y < sp) → ms'.mem y = ms.mem y := by
  apply step_goal
  · rw [hrip]; rfl
  · x86_simp [hrip, hsp, hi', ha]
    try rfl
  iterate 11 x86_step [hsp, hi', ha, hra]
  refine ⟨_, rfl, ?_, ?_, ?_, ?_, ?_⟩
  · rfl
  · simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false, rax]
    congr 1
    omega
  · simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false, rsp, hsp, BitVec.sub_add_cancel]
  · intro r hs hr
    simp only [scratch, not_or, rsp, rax, rcx, rdx, rsi, rdi] at hs hr
    by_cases h5 : r = 5
    · subst h5; simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false]
    · simp only [hr, h5, hs.1, hs.2.1, hs.2.2.1, hs.2.2.2.1, hs.2.2.2.2, ite_false]
  · intro y hy
    dsimp only
    repeat (rw [w_far _ _ _ _ (by omega)])

/-! ## The two meet -/

/-- tl0c's code for w_ld refines its semantics (the generated obligation). -/
theorem refines : Gen.w_ld.obligation E := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨⟨hlen, hspan⟩, hpi⟩ := hpre
  match vs, hlen with
  | [a, i], _ =>
  have hv := hspan (0, 32) (by simp) (by simp)
  dsimp only [List.getElem_cons_zero] at hv
  obtain ⟨hval, hw47⟩ := hv
  have hw : a.toNat + 32 < 2 ^ 64 := by omega
  have hi : i.toNat < 4 := by simpa using hpi
  have harena := arena_of_valid rfl s a.toNat 32 (by decide) hval
  obtain ⟨v, s', hev, hv, hm⟩ := src s a i harena.1 harena.2.1 harena.2.2 hw hi (by omega)
  refine ⟨⟨v, s', hev⟩, ?_⟩
  intro v' s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, hdis⟩ := hst
  simp only [hspN, List.length_cons, List.length_nil] at hK hhi hdis hret ⊢
  have hd := hdis a.toNat 32 hval
  simp only [Disjoint] at hd
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := rsp_ofNat ms sp hspN
  rw [Args, ite_cond_eq_true _ _ (by simp)] at hargs
  have ha : ms.regs rcx = a := by simpa [argReg] using hargs 0 (by simp)
  have hi' : ms.regs rax = i := by simpa [argReg] using hargs 1 (by simp)
  have hrip : ms.rip = 4198102 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq, Gen.w_ld.seg] at hstart
    exact hstart.symm
  obtain ⟨ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra a i hrip hsp (by omega) (by omega) hra2 hret ha hi' hi hw (by omega)
  refine ⟨12, ms', hex, hrip', ?_, hrsp, hregs, ?_⟩
  · rw [hrax, hv, hmem]
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hm, hmem]

end Tl0.X86.Proof.w_ld

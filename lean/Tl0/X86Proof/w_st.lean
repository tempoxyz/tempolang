/-
  tl0c's x86-64 code for exec/word.tl's w_st refines its tl0 semantics:
  Tl0.X86.Gen.w_st.obligation (the statement scripts/tl0tv.sh --lean
  generated from the code tl0tv validated), for the program the parser
  reads from the generated file's source (the #guard checks it).

  The store is one SIB-addressed mov, [d + i * 8], into the arena span,
  which the stack frame does not meet.
-/
import Tl0.Parse
import Tl0.X86Tac
import Tl0.X86Gen.w_st

set_option linter.unusedSimpArgs false

namespace Tl0.X86.Proof.w_st
open Tl0 Tl0.X86 Tl0.X86.Tac

/-- w_st as the parser reads Gen.w_st.source. -/
def prog : Program :=
  { globals := [],
    fns := [{ name := "w_st", params := ["d", "i", "v"],
              body := [Stmt.expr (Expr.intr Intr.store64
                         [Expr.bin BinOp.add (Expr.var "d") (Expr.bin BinOp.mul (Expr.num 0x0000000000000008#64) (Expr.var "i")),
                          Expr.var "v"]),
                       Stmt.ret (some (Expr.num 0x0000000000000000#64))] }] }

/-- Its environment (Env.ofProgram prog: no globals). -/
def E : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

#guard (match Parse.program Gen.w_st.source with
  | .ok p => p.fns == prog.fns
  | .error _ => false)

/-! ## The source: the call stores v as limb i of the word at d and returns 0 -/

theorem src (s : State) (d i v : Word) (hc : s.arenaCur ≠ 0) (hd1 : E.arenaBase ≤ d.toNat)
    (hd2 : d.toNat + 32 ≤ s.arenaCur) (hw : d.toNat + 32 < 2 ^ 64) (hi : i.toNat < 4)
    (hdep : s.depth + 1 ≤ maxDepth) :
    ∃ c s', EvC E "w_st" [d, i, v] s c s' ∧ c = 0 ∧
      s'.mem = s.mem.write64 (d.toNat + 8 * i.toNat) v := by
  apply Exists.intro
  apply Exists.intro
  refine ⟨?run, ?val, ?mem⟩
  case run => x86_ev
  case val => rfl
  case mem =>
    simp only [BitVec.toNat_add, BitVec.toNat_mul, BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod]
    congr 1
    omega

/-! ## The machine -/

def code : Code := [(4198160, Insn.push (Operand.reg 5), 1),
 (4198161, Insn.movMR (Operand.reg 5) 4, 3),
 (4198164, Insn.aluMI AluOp.sub (Operand.reg 4) 0x0000000000000020#64, 7),
 (4198171, Insn.movMR (Operand.mem 5 (-24#64)) 0, 7),
 (4198178, Insn.movMR (Operand.mem 5 (-16#64)) 1, 7),
 (4198185, Insn.movMR (Operand.mem 5 (-8#64)) 2, 7),
 (4198192, Insn.movRM 1 (Operand.mem 5 (-24#64)), 7),
 (4198199, Insn.movRM 0 (Operand.mem 5 (-8#64)), 7),
 (4198206, Insn.movRM 2 (Operand.mem 5 (-16#64)), 7),
 (4198213, Insn.movMR (Operand.memx 0 2 3 0x0000000000000000#64) 1, 4),
 (4198217, Insn.movImm 0 0x0000000000000000#64, 5),
 (4198222, Insn.jmp 5, 5),
 (4198227, Insn.movImm 0 0x0000000000000000#64, 5),
 (4198232, Insn.movMR (Operand.reg 4) 5, 3),
 (4198235, Insn.pop 5, 1),
 (4198236, Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_st.seg] = some code := by decide

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (d i v : Word)
    (hrip : ms.rip = 4198160) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 40 ≤ sp) (hsp2 : sp + 32 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (hd' : ms.regs rdx = d) (hi' : ms.regs rcx = i)
    (hv : ms.regs rax = v)
    (hi : i.toNat < 4) (hw : d.toNat + 32 < 2 ^ 64) (hd : d.toNat + 32 ≤ sp - 40 ∨ sp + 32 ≤ d.toNat) :
    ∃ ms', exec code 15 ms = some ms' ∧ ms'.rip = ra ∧ ms'.regs rax = 0 ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, ¬ scratch r → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 40 ≤ y ∧ y < sp) → ms'.mem y = ms.mem.write64 (d.toNat + 8 * i.toNat) v y := by
  apply step_goal
  · rw [hrip]; rfl
  · x86_simp [hrip, hsp, hi', hd', hv]
    try rfl
  iterate 14 x86_step [hsp, hi', hd', hv, hra]
  refine ⟨_, rfl, ?_, ?_, ?_, ?_, ?_⟩
  · rfl
  · simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false, rax]
    rfl
  · simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false, rsp, hsp, BitVec.sub_add_cancel]
  · intro r hs hr
    simp only [scratch, not_or, rsp, rax, rcx, rdx, rsi, rdi] at hs hr
    by_cases h5 : r = 5
    · subst h5; simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false]
    · simp only [hr, h5, hs.1, hs.2.1, hs.2.2.1, hs.2.2.2.1, hs.2.2.2.2, ite_false]
  · intro y hy
    dsimp only
    apply w_congr _ _ _ _ _ _ (by omega)
    repeat (rw [w_far _ _ _ _ (by omega)])

/-! ## The two meet -/

/-- tl0c's code for w_st refines its semantics (the generated obligation). -/
theorem refines : Gen.w_st.obligation E := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨⟨hlen, hspan⟩, hpi⟩ := hpre
  match vs, hlen with
  | [d, i, v], _ =>
  have hv := hspan (0, 32) (by simp) (by simp)
  dsimp only [List.getElem_cons_zero] at hv
  obtain ⟨hval, hw47⟩ := hv
  have hw : d.toNat + 32 < 2 ^ 64 := by omega
  have hi : i.toNat < 4 := by simpa using hpi
  have harena := arena_of_valid rfl s d.toNat 32 (by decide) hval
  obtain ⟨c, s', hev, hc, hm⟩ := src s d i v harena.1 harena.2.1 harena.2.2 hw hi (by omega)
  refine ⟨⟨c, s', hev⟩, ?_⟩
  intro c' s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, hdis⟩ := hst
  simp only [hspN, List.length_cons, List.length_nil] at hK hhi hdis hret ⊢
  have hd := hdis d.toNat 32 hval
  simp only [Disjoint] at hd
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := rsp_ofNat ms sp hspN
  rw [Args, if_pos (by simp)] at hargs
  have hd' : ms.regs rdx = d := by simpa [argReg] using hargs 0 (by simp)
  have hi' : ms.regs rcx = i := by simpa [argReg] using hargs 1 (by simp)
  have hv' : ms.regs rax = v := by simpa [argReg] using hargs 2 (by simp)
  have hrip : ms.rip = 4198160 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq, Gen.w_st.seg] at hstart
    exact hstart.symm
  obtain ⟨ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra d i v hrip hsp (by omega) (by omega) hra2 hret hd' hi' hv' hi hw (by omega)
  refine ⟨15, ms', hex, hrip', ?_, hrsp, hregs, ?_⟩
  · rw [hrax, hc]
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hm, hmem]

end Tl0.X86.Proof.w_st

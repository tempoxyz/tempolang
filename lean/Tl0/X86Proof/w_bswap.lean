/-
  tl0c's x86-64 code for exec/word.tl's w_bswap refines its tl0 semantics:
  Tl0.X86.Gen.w_bswap.obligation (the statement scripts/tl0tv.sh --lean
  generated from the code tl0tv validated), for the program the parser
  reads from the generated file's source (the #guard checks it).
-/
import Tl0.Parse
import Tl0.X86Tac
import Tl0.X86Gen.w_bswap

namespace Tl0.X86.Proof.w_bswap
open Tl0 Tl0.X86 Tl0.X86.Tac

/-- w_bswap as the parser reads Gen.w_bswap.source. -/
def prog : Program :=
  { globals := [],
    fns := [{ name := "w_bswap", params := ["x"],
              body := [Stmt.ret (some (Expr.intr Intr.bswap [Expr.var "x"]))] }] }

/-- Its environment (Env.ofProgram prog: no globals). -/
def E : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

#guard (match Parse.program Gen.w_bswap.source with
  | .ok p => p.fns == prog.fns
  | .error _ => false)

/-! ## The source: the call returns bswap x and writes nothing -/

theorem src (s : State) (x : Word) (hdep : s.depth + 1 ≤ maxDepth) :
    ∃ v s', EvC E "w_bswap" [x] s v s' ∧ v = bswap64 x ∧ s'.mem = s.mem := by
  apply Exists.intro
  apply Exists.intro
  refine ⟨?run, ?val, ?mem⟩
  case run => x86_ev
  case val => rfl
  case mem => rfl

/-! ## The machine -/

def code : Code := [(4217775, Insn.push (Operand.reg 5), 1),
 (4217776, Insn.movMR (Operand.reg 5) 4, 3),
 (4217779, Insn.aluMI AluOp.sub (Operand.reg 4) 0x0000000000000010#64, 7),
 (4217786, Insn.movMR (Operand.mem 5 (-8#64)) 0, 7),
 (4217793, Insn.movRM 0 (Operand.mem 5 (-8#64)), 7),
 (4217800, Insn.bswap 0, 3),
 (4217803, Insn.jmp 5, 5),
 (4217808, Insn.movImm 0 0x0000000000000000#64, 5),
 (4217813, Insn.movMR (Operand.reg 4) 5, 3),
 (4217816, Insn.pop 5, 1),
 (4217817, Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_bswap.seg] = some code := by decide

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (x : Word)
    (hrip : ms.rip = 4217775) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 24 ≤ sp) (hsp2 : sp + 16 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (hx : ms.regs rax = x) :
    ∃ ms', exec code 10 ms = some ms' ∧ ms'.rip = ra ∧ ms'.regs rax = bswap64 x ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, ¬ scratch r → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 24 ≤ y ∧ y < sp) → ms'.mem y = ms.mem y := by
  apply step_goal
  · rw [hrip]; rfl
  · x86_simp [hrip, hsp, hx]
    try rfl
  iterate 9 x86_step [hsp, hx, hra]
  refine ⟨_, rfl, ?_, ?_, ?_, ?_, ?_⟩
  · rfl
  · simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false, rax]
  · simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false, rsp, hsp, BitVec.sub_add_cancel]
  · intro r hs hr
    simp only [scratch, not_or, rsp, rax, rcx, rdx, rsi, rdi] at hs hr
    by_cases h5 : r = 5
    · subst h5; simp only [Fin.isValue, Fin.reduceEq, ite_true, ite_false]
    · simp only [hr, h5, hs.1, ite_false]
  · intro y hy
    dsimp only
    rw [w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega)]

/-! ## The two meet -/

/-- tl0c's code for w_bswap refines its semantics (the generated obligation). -/
theorem refines : Gen.w_bswap.obligation E := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, _⟩ := hpre
  match vs, hlen with
  | [x], _ =>
  obtain ⟨v, s', hev, hv, hm⟩ := src s x (by omega)
  refine ⟨⟨v, s', hev⟩, ?_⟩
  intro v' s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, _⟩ := hst
  simp only [hspN, List.length_cons, List.length_nil] at hK hhi hret ⊢
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := rsp_ofNat ms sp hspN
  have hx : ms.regs rax = x := by
    rw [Args, if_pos (by simp)] at hargs
    simpa [argReg] using hargs 0 (by simp)
  have hrip : ms.rip = 4217775 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq, Gen.w_bswap.seg] at hstart
    exact hstart.symm
  obtain ⟨ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra x hrip hsp (by omega) (by omega) hra2 hret hx
  refine ⟨10, ms', hex, hrip', ?_, hrsp, hregs, ?_⟩
  · rw [hrax, hv]
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hm, hmem]

end Tl0.X86.Proof.w_bswap

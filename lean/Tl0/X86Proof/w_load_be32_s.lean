/-
  tl0c's x86-64 code for exec/word.tl's w_load_be32_s refines its tl0 semantics:
  Tl0.X86.Gen.w_load_be32_s.obligation (the statement scripts/tl0tv.sh --lean
  generated from the code tl0tv validated), for the program the parser
  reads from the generated file's source (the #guard checks it).

  Four loads from the span at p, four byte swaps, four stores to the span
  at d (which may overlap p: every load comes before the first store, in
  the source and in the code). The code first traps unless each span
  ends below 2^47 (the contract's bound), then addresses both spans by
  displacement, with no carry checks.
-/
import Tl0.Parse
import Tl0.X86Tac
import Tl0.X86Gen.w_load_be32_s

set_option linter.unusedSimpArgs false

namespace Tl0.X86.Proof.w_load_be32_s
open Tl0 Tl0.X86 Tl0.X86.Tac

/-- w_load_be32_s as the parser reads Gen.w_load_be32_s.source. -/
def prog : Program :=
  { globals := [],
    fns := [{ name := "w_load_be32_s",
              params := ["d", "p"],
              body := [Tl0.Stmt.decl "x0" (Tl0.Expr.intr (Tl0.Intr.load64) [Tl0.Expr.var "p"]),
                       Tl0.Stmt.decl
                         "x1"
                         (Tl0.Expr.intr
                           (Tl0.Intr.load64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "p") (Tl0.Expr.num 0x0000000000000008#64)]),
                       Tl0.Stmt.decl
                         "x2"
                         (Tl0.Expr.intr
                           (Tl0.Intr.load64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "p") (Tl0.Expr.num 0x0000000000000010#64)]),
                       Tl0.Stmt.decl
                         "x3"
                         (Tl0.Expr.intr
                           (Tl0.Intr.load64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "p") (Tl0.Expr.num 0x0000000000000018#64)]),
                       Tl0.Stmt.decl "l3" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "x0"]),
                       Tl0.Stmt.decl "l2" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "x1"]),
                       Tl0.Stmt.decl "l1" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "x2"]),
                       Tl0.Stmt.decl "l0" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "x3"]),
                       Tl0.Stmt.expr (Tl0.Expr.intr (Tl0.Intr.store64) [Tl0.Expr.var "d", Tl0.Expr.var "l0"]),
                       Tl0.Stmt.expr
                         (Tl0.Expr.intr
                           (Tl0.Intr.store64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "d") (Tl0.Expr.num 0x0000000000000008#64),
                            Tl0.Expr.var "l1"]),
                       Tl0.Stmt.expr
                         (Tl0.Expr.intr
                           (Tl0.Intr.store64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "d") (Tl0.Expr.num 0x0000000000000010#64),
                            Tl0.Expr.var "l2"]),
                       Tl0.Stmt.expr
                         (Tl0.Expr.intr
                           (Tl0.Intr.store64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "d") (Tl0.Expr.num 0x0000000000000018#64),
                            Tl0.Expr.var "l3"]),
                       Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000000#64))] }] }

/-- Its environment (Env.ofProgram prog: no globals). -/
def E : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

#guard (match Parse.program Gen.w_load_be32_s.source with
  | .ok p => p.fns == prog.fns
  | .error _ => false)

/-- Four limbs written at dst. -/
def stores (m : Mem) (dst : Nat) (v0 v1 v2 v3 : Word) : Mem :=
  (((m.write64 dst v0).write64 (dst + 8) v1).write64 (dst + 16) v2).write64 (dst + 24) v3

/-- The 32 bytes at src, big-endian, written at dst as four little-endian
limbs: limb k is src's word 3 - k byte-reversed. -/
def be32 (m : Mem) (dst src : Nat) : Mem :=
  stores m dst (bswap64 (m.read64 (src + 24))) (bswap64 (m.read64 (src + 16)))
    (bswap64 (m.read64 (src + 8))) (bswap64 (m.read64 src))

/-! ## The source: the call returns 0 with the 32 bytes at p converted into d -/

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
theorem src (s : State) (d p : Word) (hc : s.arenaCur ≠ 0)
    (hd1 : E.arenaBase ≤ d.toNat) (hd2 : d.toNat + 32 ≤ s.arenaCur)
    (hp1 : E.arenaBase ≤ p.toNat) (hp2 : p.toNat + 32 ≤ s.arenaCur)
    (hwd : d.toNat + 32 < 2 ^ 64) (hwp : p.toNat + 32 < 2 ^ 64) (hdep : s.depth + 1 ≤ maxDepth) :
    ∃ c s', EvC E "w_load_be32_s" [d, p] s c s' ∧ c = 0 ∧
      s'.mem = be32 s.mem d.toNat p.toNat := by
  have td8 := toNat_add_lt d 8 (by omega)
  have td16 := toNat_add_lt d 16 (by omega)
  have td24 := toNat_add_lt d 24 (by omega)
  have tp8 := toNat_add_lt p 8 (by omega)
  have tp16 := toNat_add_lt p 16 (by omega)
  have tp24 := toNat_add_lt p 24 (by omega)
  apply Exists.intro
  apply Exists.intro
  refine ⟨?run, ?val, ?mem⟩
  case run => x86_ev
  case val => rfl
  case mem =>
    dsimp only
    simp only [be32, stores, td8, td16, td24, tp8, tp16, tp24]

/-! ## The machine -/

def code : Code := [(4218572, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4218573, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4218576, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x0000000000000050#64, 7),
 (4218583, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 7) 0, 3),
 (4218586, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 1, 3),
 (4218589, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.reg 6), 3),
 (4218592, Tl0.X86.Insn.movImm 1 0x00007fffffffffe0#64, 10),
 (4218602, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 0) 1, 3),
 (4218605, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) (-24068), 6),
 (4218611, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.reg 7), 3),
 (4218614, Tl0.X86.Insn.movImm 1 0x00007fffffffffe0#64, 10),
 (4218624, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 0) 1, 3),
 (4218627, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) (-24090), 6),
 (4218633, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000000#64), 3),
 (4218636, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-8#64)) 0, 7),
 (4218643, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000008#64), 4),
 (4218647, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-16#64)) 0, 7),
 (4218654, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000010#64), 4),
 (4218658, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-24#64)) 0, 7),
 (4218665, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000018#64), 4),
 (4218669, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-32#64)) 0, 7),
 (4218676, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 (-8#64)), 7),
 (4218683, Tl0.X86.Insn.bswap 0, 3),
 (4218686, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-40#64)) 0, 7),
 (4218693, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 (-16#64)), 7),
 (4218700, Tl0.X86.Insn.bswap 0, 3),
 (4218703, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-48#64)) 0, 7),
 (4218710, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 (-24#64)), 7),
 (4218717, Tl0.X86.Insn.bswap 0, 3),
 (4218720, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-56#64)) 0, 7),
 (4218727, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 (-32#64)), 7),
 (4218734, Tl0.X86.Insn.bswap 0, 3),
 (4218737, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-64#64)) 0, 7),
 (4218744, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-64#64)), 7),
 (4218751, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000000#64) 1, 3),
 (4218754, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-56#64)), 7),
 (4218761, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000008#64) 1, 4),
 (4218765, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-48#64)), 7),
 (4218772, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000010#64) 1, 4),
 (4218776, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-40#64)), 7),
 (4218783, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000018#64) 1, 4),
 (4218787, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4218792, Tl0.X86.Insn.jmp 5, 5),
 (4218797, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4218802, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4218805, Tl0.X86.Insn.pop 5, 1),
 (4218806, Tl0.X86.Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_load_be32_s.seg] = some code := by decide

set_option maxHeartbeats 16000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (d p : Word)
    (hrip : ms.rip = 4218572) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 88 ≤ sp) (hsp2 : sp + 24 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (hdst : ms.regs rcx = d) (hsrc : ms.regs rax = p)
    (hwd : d.toNat + 32 < 2 ^ 47) (hwp : p.toNat + 32 < 2 ^ 47)
    (hdd : d.toNat + 32 ≤ sp - 88 ∨ sp + 24 ≤ d.toNat)
    (hpd : p.toNat + 32 ≤ sp - 88 ∨ sp + 24 ≤ p.toNat) :
    ∃ ms', exec code 46 ms = some ms' ∧ ms'.rip = ra ∧ ms'.regs rax = 0 ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, ¬ scratch r → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 88 ≤ y ∧ y < sp) → ms'.mem y = be32 ms.mem d.toNat p.toNat y := by
  apply step_goal
  · rw [hrip]; rfl
  · x86_simp [hrip, hsp, hdst, hsrc]
    try rfl
  iterate 45 x86_step [hsp, hdst, hsrc, hra]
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
    simp only [be32, stores]
    iterate 4
      apply w_congr2 _ _ _ _ _ _ _ (by omega) (by first | rfl | (congr 2; omega))
    repeat (rw [w_far _ _ _ _ (by omega)])

/-! ## The two meet -/

set_option maxRecDepth 100000 in
/-- tl0c's code for w_load_be32_s refines its semantics (the generated obligation). -/
theorem refines : Gen.w_load_be32_s.obligation E := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, hspan⟩ := hpre
  match vs, hlen with
  | [d, p], _ =>
  have hv0 := hspan (0, 32) (by simp) (by simp)
  have hv1 := hspan (1, 32) (by simp) (by simp)
  dsimp only [List.getElem_cons_zero, List.getElem_cons_succ] at hv0 hv1
  obtain ⟨hval0, hw0⟩ := hv0
  obtain ⟨hval1, hw1⟩ := hv1
  have ha0 := arena_of_valid rfl s d.toNat 32 (by decide) hval0
  have ha1 := arena_of_valid rfl s p.toNat 32 (by decide) hval1
  obtain ⟨c, s', hev, hc, hm⟩ :=
    src s d p ha0.1 ha0.2.1 ha0.2.2 ha1.2.1 ha1.2.2 (by omega) (by omega) (by omega)
  refine ⟨⟨c, s', hev⟩, ?_⟩
  intro c' s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, hdis⟩ := hst
  simp only [hspN, List.length_cons, List.length_nil] at hK hhi hdis hret ⊢
  have hdd := hdis d.toNat 32 hval0
  have hpd := hdis p.toNat 32 hval1
  simp only [Disjoint] at hdd hpd
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := rsp_ofNat ms sp hspN
  rw [Args, if_pos (by simp)] at hargs
  have hdst : ms.regs rcx = d := by simpa [argReg] using hargs 0 (by simp)
  have hsrc : ms.regs rax = p := by simpa [argReg] using hargs 1 (by simp)
  have hrip : ms.rip = 4218572 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq] at hstart
    rw [← hstart]
    rfl
  obtain ⟨ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra d p hrip hsp (by omega) (by omega) hra2 hret hdst hsrc hw0 hw1 (by omega) (by omega)
  refine ⟨46, ms', hex, hrip', ?_, hrsp, hregs, ?_⟩
  · rw [hrax, hc]
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hm, hmem]

end Tl0.X86.Proof.w_load_be32_s

/-
  tl0c's x86-64 code for exec/word.tl's w_store_be32_s refines its tl0 semantics:
  Tl0.X86.Gen.w_store_be32_s.obligation (the statement scripts/tl0tv.sh --lean
  generated from the code tl0tv validated), for the program the parser
  reads from the generated file's source (the #guard checks it).

  Four loads from the span at a, four byte swaps, four stores to the span
  at p (which may overlap a: every load comes before the first store, in
  the source and in the code).
-/
import Tl0.Parse
import Tl0.X86Tac
import Tl0.X86Gen.w_store_be32_s

set_option linter.unusedSimpArgs false

namespace Tl0.X86.Proof.w_store_be32_s
open Tl0 Tl0.X86 Tl0.X86.Tac

/-- w_store_be32_s as the parser reads Gen.w_store_be32_s.source. -/
def prog : Program :=
  { globals := [],
    fns := [{ name := "w_store_be32_s",
              params := ["p", "a"],
              body := [Tl0.Stmt.decl "l0" (Tl0.Expr.intr (Tl0.Intr.load64) [Tl0.Expr.var "a"]),
                       Tl0.Stmt.decl
                         "l1"
                         (Tl0.Expr.intr
                           (Tl0.Intr.load64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000008#64)]),
                       Tl0.Stmt.decl
                         "l2"
                         (Tl0.Expr.intr
                           (Tl0.Intr.load64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000010#64)]),
                       Tl0.Stmt.decl
                         "l3"
                         (Tl0.Expr.intr
                           (Tl0.Intr.load64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000018#64)]),
                       Tl0.Stmt.decl "b3" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "l3"]),
                       Tl0.Stmt.decl "b2" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "l2"]),
                       Tl0.Stmt.decl "b1" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "l1"]),
                       Tl0.Stmt.decl "b0" (Tl0.Expr.intr (Tl0.Intr.bswap) [Tl0.Expr.var "l0"]),
                       Tl0.Stmt.expr (Tl0.Expr.intr (Tl0.Intr.store64) [Tl0.Expr.var "p", Tl0.Expr.var "b3"]),
                       Tl0.Stmt.expr
                         (Tl0.Expr.intr
                           (Tl0.Intr.store64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "p") (Tl0.Expr.num 0x0000000000000008#64),
                            Tl0.Expr.var "b2"]),
                       Tl0.Stmt.expr
                         (Tl0.Expr.intr
                           (Tl0.Intr.store64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "p") (Tl0.Expr.num 0x0000000000000010#64),
                            Tl0.Expr.var "b1"]),
                       Tl0.Stmt.expr
                         (Tl0.Expr.intr
                           (Tl0.Intr.store64)
                           [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "p") (Tl0.Expr.num 0x0000000000000018#64),
                            Tl0.Expr.var "b0"]),
                       Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000000#64))] }] }

/-- Its environment (Env.ofProgram prog: no globals). -/
def E : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

#guard (match Parse.program Gen.w_store_be32_s.source with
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

/-! ## The source: the call returns 0 with the 32 bytes at a converted into p -/

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
theorem src (s : State) (p a : Word) (hc : s.arenaCur ≠ 0)
    (hd1 : E.arenaBase ≤ p.toNat) (hd2 : p.toNat + 32 ≤ s.arenaCur)
    (hp1 : E.arenaBase ≤ a.toNat) (hp2 : a.toNat + 32 ≤ s.arenaCur)
    (hwd : p.toNat + 32 < 2 ^ 64) (hwp : a.toNat + 32 < 2 ^ 64) (hdep : s.depth + 1 ≤ maxDepth) :
    ∃ c s', EvC E "w_store_be32_s" [p, a] s c s' ∧ c = 0 ∧
      s'.mem = be32 s.mem p.toNat a.toNat := by
  have td8 := toNat_add_lt p 8 (by omega)
  have td16 := toNat_add_lt p 16 (by omega)
  have td24 := toNat_add_lt p 24 (by omega)
  have tp8 := toNat_add_lt a 8 (by omega)
  have tp16 := toNat_add_lt a 16 (by omega)
  have tp24 := toNat_add_lt a 24 (by omega)
  apply Exists.intro
  apply Exists.intro
  refine ⟨?run, ?val, ?mem⟩
  case run => x86_ev
  case val => rfl
  case mem =>
    dsimp only
    simp only [be32, stores, td8, td16, td24, tp8, tp16, tp24]

/-! ## The machine -/

def code : Code := [(4219710, Insn.push (Operand.reg 5), 1),
 (4219711, Insn.movMR (Operand.reg 5) 4, 3),
 (4219714, Insn.aluMI (AluOp.sub) (Operand.reg 4) 0x0000000000000050#64, 7),
 (4219721, Insn.movMR (Operand.reg 6) 0, 3),
 (4219724, Insn.movMR (Operand.reg 7) 1, 3),
 (4219727, Insn.movRM 0 (Operand.mem 6 0x0000000000000000#64), 3),
 (4219730, Insn.movMR (Operand.mem 5 (-8#64)) 0, 7),
 (4219737, Insn.movMR (Operand.reg 0) 6, 3),
 (4219740, Insn.aluMI (AluOp.add) (Operand.reg 0) 0x0000000000000008#64, 6),
 (4219746, Insn.jcc (Cond.b) (-25209), 6),
 (4219752, Insn.movRM 0 (Operand.mem 0 0x0000000000000000#64), 3),
 (4219755, Insn.movMR (Operand.mem 5 (-16#64)) 0, 7),
 (4219762, Insn.movMR (Operand.reg 0) 6, 3),
 (4219765, Insn.aluMI (AluOp.add) (Operand.reg 0) 0x0000000000000010#64, 6),
 (4219771, Insn.jcc (Cond.b) (-25234), 6),
 (4219777, Insn.movRM 0 (Operand.mem 0 0x0000000000000000#64), 3),
 (4219780, Insn.movMR (Operand.mem 5 (-24#64)) 0, 7),
 (4219787, Insn.movMR (Operand.reg 0) 6, 3),
 (4219790, Insn.aluMI (AluOp.add) (Operand.reg 0) 0x0000000000000018#64, 6),
 (4219796, Insn.jcc (Cond.b) (-25259), 6),
 (4219802, Insn.movRM 0 (Operand.mem 0 0x0000000000000000#64), 3),
 (4219805, Insn.movMR (Operand.mem 5 (-32#64)) 0, 7),
 (4219812, Insn.bswap 0, 3),
 (4219815, Insn.movMR (Operand.mem 5 (-40#64)) 0, 7),
 (4219822, Insn.movRM 0 (Operand.mem 5 (-24#64)), 7),
 (4219829, Insn.bswap 0, 3),
 (4219832, Insn.movMR (Operand.mem 5 (-48#64)) 0, 7),
 (4219839, Insn.movRM 0 (Operand.mem 5 (-16#64)), 7),
 (4219846, Insn.bswap 0, 3),
 (4219849, Insn.movMR (Operand.mem 5 (-56#64)) 0, 7),
 (4219856, Insn.movRM 0 (Operand.mem 5 (-8#64)), 7),
 (4219863, Insn.bswap 0, 3),
 (4219866, Insn.movMR (Operand.mem 5 (-64#64)) 0, 7),
 (4219873, Insn.movRM 1 (Operand.mem 5 (-40#64)), 7),
 (4219880, Insn.movMR (Operand.mem 7 0x0000000000000000#64) 1, 3),
 (4219883, Insn.movMR (Operand.reg 0) 7, 3),
 (4219886, Insn.aluMI (AluOp.add) (Operand.reg 0) 0x0000000000000008#64, 6),
 (4219892, Insn.jcc (Cond.b) (-25355), 6),
 (4219898, Insn.movRM 1 (Operand.mem 5 (-48#64)), 7),
 (4219905, Insn.movMR (Operand.mem 0 0x0000000000000000#64) 1, 3),
 (4219908, Insn.movMR (Operand.reg 0) 7, 3),
 (4219911, Insn.aluMI (AluOp.add) (Operand.reg 0) 0x0000000000000010#64, 6),
 (4219917, Insn.jcc (Cond.b) (-25380), 6),
 (4219923, Insn.movRM 1 (Operand.mem 5 (-56#64)), 7),
 (4219930, Insn.movMR (Operand.mem 0 0x0000000000000000#64) 1, 3),
 (4219933, Insn.movMR (Operand.reg 0) 7, 3),
 (4219936, Insn.aluMI (AluOp.add) (Operand.reg 0) 0x0000000000000018#64, 6),
 (4219942, Insn.jcc (Cond.b) (-25405), 6),
 (4219948, Insn.movRM 1 (Operand.mem 5 (-64#64)), 7),
 (4219955, Insn.movMR (Operand.mem 0 0x0000000000000000#64) 1, 3),
 (4219958, Insn.movImm 0 0x0000000000000000#64, 5),
 (4219963, Insn.jmp 5, 5),
 (4219968, Insn.movImm 0 0x0000000000000000#64, 5),
 (4219973, Insn.movMR (Operand.reg 4) 5, 3),
 (4219976, Insn.pop 5, 1),
 (4219977, Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_store_be32_s.seg] = some code := by decide

set_option maxHeartbeats 16000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (p a : Word)
    (hrip : ms.rip = 4219710) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 88 ≤ sp) (hsp2 : sp + 24 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (hdst : ms.regs rcx = p) (hsrc : ms.regs rax = a)
    (hwd : p.toNat + 32 < 2 ^ 64) (hwp : a.toNat + 32 < 2 ^ 64)
    (hdd : p.toNat + 32 ≤ sp - 88 ∨ sp + 24 ≤ p.toNat)
    (hpd : a.toNat + 32 ≤ sp - 88 ∨ sp + 24 ≤ a.toNat) :
    ∃ ms', exec code 55 ms = some ms' ∧ ms'.rip = ra ∧ ms'.regs rax = 0 ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, ¬ scratch r → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 88 ≤ y ∧ y < sp) → ms'.mem y = be32 ms.mem p.toNat a.toNat y := by
  apply step_goal
  · rw [hrip]; rfl
  · x86_simp [hrip, hsp, hdst, hsrc]
    try rfl
  iterate 54 x86_step [hsp, hdst, hsrc, hra]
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
/-- tl0c's code for w_store_be32_s refines its semantics (the generated obligation). -/
theorem refines : Gen.w_store_be32_s.obligation E := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, hspan⟩ := hpre
  match vs, hlen with
  | [p, a], _ =>
  have hv0 := hspan (0, 32) (by simp) (by simp)
  have hv1 := hspan (1, 32) (by simp) (by simp)
  dsimp only [List.getElem_cons_zero, List.getElem_cons_succ] at hv0 hv1
  obtain ⟨hval0, hw0⟩ := hv0
  obtain ⟨hval1, hw1⟩ := hv1
  have ha0 := arena_of_valid rfl s p.toNat 32 (by decide) hval0
  have ha1 := arena_of_valid rfl s a.toNat 32 (by decide) hval1
  obtain ⟨c, s', hev, hc, hm⟩ :=
    src s p a ha0.1 ha0.2.1 ha0.2.2 ha1.2.1 ha1.2.2 hw0 hw1 (by omega)
  refine ⟨⟨c, s', hev⟩, ?_⟩
  intro c' s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, hdis⟩ := hst
  simp only [hspN, List.length_cons, List.length_nil] at hK hhi hdis hret ⊢
  have hdd := hdis p.toNat 32 hval0
  have hpd := hdis a.toNat 32 hval1
  simp only [Disjoint] at hdd hpd
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := rsp_ofNat ms sp hspN
  rw [Args, if_pos (by simp)] at hargs
  have hdst : ms.regs rcx = p := by simpa [argReg] using hargs 0 (by simp)
  have hsrc : ms.regs rax = a := by simpa [argReg] using hargs 1 (by simp)
  have hrip : ms.rip = 4219710 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq] at hstart
    rw [← hstart]
    rfl
  obtain ⟨ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra p a hrip hsp (by omega) (by omega) hra2 hret hdst hsrc hw0 hw1 (by omega) (by omega)
  refine ⟨55, ms', hex, hrip', ?_, hrsp, hregs, ?_⟩
  · rw [hrax, hc]
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hm, hmem]

end Tl0.X86.Proof.w_store_be32_s

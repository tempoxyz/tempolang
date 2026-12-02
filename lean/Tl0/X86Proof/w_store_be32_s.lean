/-
  tl0c's x86-64 code for exec/word.tl's w_store_be32_s refines its tl0 semantics:
  Tl0.X86.Gen.w_store_be32_s.obligation (the statement scripts/tl0tv.sh --lean
  generated from the code tl0tv validated), for the program the parser
  reads from the generated file's source (the #guard checks it).

  Four loads from the span at a, four byte swaps, four stores to the span
  at p (which may overlap a: every load comes before the first store, in
  the source and in the code). The code first traps unless each span
  ends below 2^47 (the contract's bound), then addresses both spans by
  displacement, with no carry checks.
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

def code : Code := [(4219035, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4219036, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4219039, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x0000000000000050#64, 7),
 (4219046, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 7) 0, 3),
 (4219049, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 1, 3),
 (4219052, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.reg 6), 3),
 (4219055, Tl0.X86.Insn.movImm 1 0x00007fffffffffe0#64, 10),
 (4219065, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 0) 1, 3),
 (4219068, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) (-24531), 6),
 (4219074, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.reg 7), 3),
 (4219077, Tl0.X86.Insn.movImm 1 0x00007fffffffffe0#64, 10),
 (4219087, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 0) 1, 3),
 (4219090, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) (-24553), 6),
 (4219096, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000000#64), 3),
 (4219099, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-8#64)) 0, 7),
 (4219106, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000008#64), 4),
 (4219110, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-16#64)) 0, 7),
 (4219117, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000010#64), 4),
 (4219121, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-24#64)) 0, 7),
 (4219128, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 7 0x0000000000000018#64), 4),
 (4219132, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-32#64)) 0, 7),
 (4219139, Tl0.X86.Insn.bswap 0, 3),
 (4219142, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-40#64)) 0, 7),
 (4219149, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 (-24#64)), 7),
 (4219156, Tl0.X86.Insn.bswap 0, 3),
 (4219159, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-48#64)) 0, 7),
 (4219166, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 (-16#64)), 7),
 (4219173, Tl0.X86.Insn.bswap 0, 3),
 (4219176, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-56#64)) 0, 7),
 (4219183, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 (-8#64)), 7),
 (4219190, Tl0.X86.Insn.bswap 0, 3),
 (4219193, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 (-64#64)) 0, 7),
 (4219200, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-40#64)), 7),
 (4219207, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000000#64) 1, 3),
 (4219210, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-48#64)), 7),
 (4219217, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000008#64) 1, 4),
 (4219221, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-56#64)), 7),
 (4219228, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000010#64) 1, 4),
 (4219232, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 (-64#64)), 7),
 (4219239, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 6 0x0000000000000018#64) 1, 4),
 (4219243, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4219248, Tl0.X86.Insn.jmp 5, 5),
 (4219253, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4219258, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4219261, Tl0.X86.Insn.pop 5, 1),
 (4219262, Tl0.X86.Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_store_be32_s.seg] = some code := by decide

set_option maxHeartbeats 16000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (p a : Word)
    (hrip : ms.rip = 4219035) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 88 ≤ sp) (hsp2 : sp + 24 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (hdst : ms.regs rcx = p) (hsrc : ms.regs rax = a)
    (hwd : p.toNat + 32 < 2 ^ 47) (hwp : a.toNat + 32 < 2 ^ 47)
    (hdd : p.toNat + 32 ≤ sp - 88 ∨ sp + 24 ≤ p.toNat)
    (hpd : a.toNat + 32 ≤ sp - 88 ∨ sp + 24 ≤ a.toNat) :
    ∃ ms', exec code 45 ms = some ms' ∧ ms'.rip = ra ∧ ms'.regs rax = 0 ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, ¬ scratch r → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 88 ≤ y ∧ y < sp) → ms'.mem y = be32 ms.mem p.toNat a.toNat y := by
  apply step_goal
  · rw [hrip]; rfl
  · x86_simp [hrip, hsp, hdst, hsrc]
    try rfl
  iterate 44 x86_step [hsp, hdst, hsrc, hra]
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
    src s p a ha0.1 ha0.2.1 ha0.2.2 ha1.2.1 ha1.2.2 (by omega) (by omega) (by omega)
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
  have hrip : ms.rip = 4219035 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq] at hstart
    rw [← hstart]
    rfl
  obtain ⟨ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra p a hrip hsp (by omega) (by omega) hra2 hret hdst hsrc hw0 hw1 (by omega) (by omega)
  refine ⟨45, ms', hex, hrip', ?_, hrsp, hregs, ?_⟩
  · rw [hrax, hc]
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hm, hmem]

end Tl0.X86.Proof.w_store_be32_s

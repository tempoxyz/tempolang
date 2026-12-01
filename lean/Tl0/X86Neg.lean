/-
  tl0c's x86-64 code for exec/word.tl's w_neg_s (d = 0 - a mod 2^256)
  refines its tl0 semantics: Tl0.X86.Gen.w_neg_s.obligation (scripts/tl0tv.sh
  --lean with CALLS=w_store4_s DEPTH=2), proved for the program of
  Tl0/WordNegAst.lean as Tl0/X86Sub.lean proves w_sub_s's. The limbs are
  the borrow chain's (negL); setne's flag is the source's != (ne_zero).
-/
import Tl0.X86Add
import Tl0.WordNegAst
import Tl0.X86Gen.w_neg_s

namespace Tl0.X86.Neg
open Tl0 Tl0.X86 Tl0.X86.Sym Tl0.X86.Add

/-- The program's environment (Env.ofProgram wordNeg: no globals). -/
def E2 : Env := { fns := Tl0.Examples.wordNeg.fns, globals := [], dataEnd := dataBase }

/-! ## The source -/

/-- The negation's limbs, as w_neg_s computes them from its four loads. -/
def negL (m : Mem) (a : Word) : Word × Word × Word × Word :=
  let l0 := m.read64 a.toNat
  let l1 := m.read64 (a + 8#64).toNat
  let l2 := m.read64 (a + 16#64).toNat
  let l3 := m.read64 (a + 24#64).toNat
  let r0 := 0 - l0
  let w := bool (l0 != 0)
  let r1 := 0 - l1 - w
  let w := bool ((l1 ||| w) != 0)
  let r2 := 0 - l2 - w
  let w := bool ((l2 ||| w) != 0)
  let r3 := 0 - l3 - w
  (r0, r1, r2, r3)

open Tl0.Examples in
set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
/-- The source: the call ends normally, returns 0 and stores the four limbs. -/
theorem src (s : State) (d a : Word) (hc : s.arenaCur ≠ 0)
    (ha1 : E0.arenaBase ≤ a.toNat) (ha2 : a.toNat + 32 ≤ s.arenaCur)
    (hd1 : E0.arenaBase ≤ d.toNat) (hd2 : d.toNat + 32 ≤ s.arenaCur)
    (haw : a.toNat + 32 < 2 ^ 64) (hdw : d.toNat + 32 < 2 ^ 64)
    (hdep : s.depth + 3 ≤ maxDepth) :
    ∃ c s', EvC E2 "w_neg_s" [d, a] s c s' ∧ c = 0 ∧
      s'.mem = Word.stores s.mem d.toNat (negL s.mem a).1 (negL s.mem a).2.1 (negL s.mem a).2.2.1
        (negL s.mem a).2.2.2 := by
  have ta8 := toNat_add_k a 8 (by omega) (by omega)
  have ta16 := toNat_add_k a 16 (by omega) (by omega)
  have ta24 := toNat_add_k a 24 (by omega) (by omega)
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

theorem z64 : (0#64 : Word) = 0 := rfl

theorem bne_dec (x y : Word) : (x != y) = !decide (x = y) := rfl

theorem sub0 (x : Word) : x - 0 = x := by simp

/-- cmp x, 0; setne: the flag is x != 0. -/
theorem ne_zero (x : Word) : (!decide (x - 0 = 0)) = (x != 0) := by
  have e : x - 0 = x := by simp
  rw [e]
  rfl

def codeN : Code := [(4201710, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4201711, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4201714, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x0000000000000060#64, 7),
 (4201721, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4201724, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffb0#64) 1, 7),
 (4201731, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 6 0x0000000000000000#64), 3),
 (4201734, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xfffffffffffffff8#64) 0, 7),
 (4201741, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 6 0x0000000000000008#64), 4),
 (4201745, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xfffffffffffffff0#64) 0, 7),
 (4201752, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 6 0x0000000000000010#64), 4),
 (4201756, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64) 0, 7),
 (4201763, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 6 0x0000000000000018#64), 4),
 (4201767, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffe0#64) 0, 7),
 (4201774, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4201779, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xfffffffffffffff8#64), 7),
 (4201786, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201789, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffd8#64) 0, 7),
 (4201796,
  Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0xfffffffffffffff8#64) 0x0000000000000000#64,
  11),
 (4201807, Tl0.X86.Insn.setcc (Tl0.X86.Cond.ne) 0, 3),
 (4201810, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201813, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4201816, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4201821, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xfffffffffffffff0#64), 7),
 (4201828, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201831, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 6), 3),
 (4201834, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201837, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffc8#64) 0, 7),
 (4201844, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xfffffffffffffff0#64), 7),
 (4201851, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.or) 0 (Tl0.X86.Operand.reg 6), 3),
 (4201854, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 0) 0x0000000000000000#64, 6),
 (4201860, Tl0.X86.Insn.setcc (Tl0.X86.Cond.ne) 0, 3),
 (4201863, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201866, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4201869, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4201874, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64), 7),
 (4201881, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201884, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 6), 3),
 (4201887, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201890, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffc0#64) 0, 7),
 (4201897, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64), 7),
 (4201904, Tl0.X86.Insn.aluRM (Tl0.X86.AluOp.or) 0 (Tl0.X86.Operand.reg 6), 3),
 (4201907, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 0) 0x0000000000000000#64, 6),
 (4201913, Tl0.X86.Insn.setcc (Tl0.X86.Cond.ne) 0, 3),
 (4201916, Tl0.X86.Insn.movzx8 0 0, 3),
 (4201919, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4201922, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4201927, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0xffffffffffffffe0#64), 7),
 (4201934, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201937, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.reg 6), 3),
 (4201940, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 0) 1, 3),
 (4201943, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffb8#64) 0, 7),
 (4201950, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffffb0#64), 6),
 (4201956, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffffd8#64), 6),
 (4201962, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffffc8#64), 6),
 (4201968, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffffc0#64), 6),
 (4201974, Tl0.X86.Insn.push (Tl0.X86.Operand.mem 5 0xffffffffffffffb8#64), 6),
 (4201980, Tl0.X86.Insn.call (-3294), 5),
 (4201985, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 4) 0x0000000000000028#64, 7),
 (4201992, Tl0.X86.Insn.jmp 5, 5),
 (4201997, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4202002, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4202005, Tl0.X86.Insn.pop 5, 1),
 (4202006, Tl0.X86.Insn.ret, 1)]

def code : Code := codeN ++ Word.code

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_neg_s.seg, Gen.w_neg_s.seg1] = some code := by decide

theorem hag : Agrees code Word.code :=
  agrees_two codeN Word.code 4201710 4202007 (inRange_of_all _ _ _ (by decide))
    (Or.inl (inRange_of_all _ _ _ (by decide)))

/-- The executor's state at entry: the arguments in rcx and rax, rsp = S. -/
def A0 (ms : MState) (a d : Word) : Abs :=
  { rip := 4201710,
    regs := fun r => if r = rsp then some (.fp 0) else if r = 0 then some (.v a) else if r = 1 then some (.v d)
      else some (.v (ms.regs r)),
    slots := fun _ => none, dmem := ms.mem, cf := ms.cf, zf := ms.zf, sf := ms.sf, of := ms.of }

set_option maxRecDepth 100000 in
set_option maxHeartbeats 0 in
set_option linter.unusedSimpArgs false in
/-- The code returns 0 with the four limbs stored, rsp and the callee-saved registers back. -/
theorem run (ms : MState) (ra : Nat) (a d : Word) (hF : FrameOk (ms.regs rsp) 160 8)
    (hr0 : ms.regs 0 = a) (hr1 : ms.regs 1 = d) (hrip : ms.rip = 4201710)
    (hret : ms.mem.read64 (ms.regs rsp).toNat = BitVec.ofNat 64 ra) (hra : ra < 2 ^ 64)
    (ha : Disjoint a.toNat 32 ((ms.regs rsp).toNat - 160) ((ms.regs rsp).toNat + 24))
    (hd : Disjoint d.toNat 32 ((ms.regs rsp).toNat - 160) ((ms.regs rsp).toNat + 24))
    (haw : a.toNat + 32 < 2 ^ 47) (hdw : d.toNat + 32 < 2 ^ 47) :
    ∃ n ms', exec code n ms = some ms' ∧
      Returned ms ms' ra 0
        (Word.stores ms.mem d.toNat (negL ms.mem a).1 (negL ms.mem a).2.1 (negL ms.mem a).2.2.1
          (negL ms.mem a).2.2.2) 160 := by
  unfold Returned
  generalize hS : ms.regs rsp = S at hF ha hd hret ⊢
  have h0 : Holds S 160 (A0 ms a d) ms := by
    refine ⟨hrip, ?_, fun e w h => by simp [A0] at h, fun x _ => rfl, rfl, rfl, rfl, rfl⟩
    intro r v hv
    simp only [A0] at hv
    split at hv
    · rename_i h; subst h; simp only [Option.some.injEq] at hv; subst hv; simp [Val.eval, hS]
    · split at hv
      · rename_i h; subst h; simp only [Option.some.injEq] at hv; subst hv; exact hr0
      · split at hv
        · rename_i h; subst h; simp only [Option.some.injEq] at hv; subst hv; exact hr1
        · simp only [Option.some.injEq] at hv; subst hv; rfl
  have hFW := hF
  unfold FrameOk at hFW
  unfold Disjoint at ha hd
  have ta8 := Word.toNat_add_lt a 8 (by omega)
  have ta16 := Word.toNat_add_lt a 16 (by omega)
  have ta24 := Word.toNat_add_lt a 24 (by omega)
  -- to the call
  obtain ⟨R, hR, key⟩ := absRun_gen hF code 200 h0
  simp (config := { decide := true, maxSteps := 10000000 }) only [A0, absRun, fetch, code, codeN, Word.code, List.lookup,
    List.cons_append, List.nil_append, stops, absStep, rdV, wrV, rdFp, upd, slotSet, forget, afterStore4,
    inWin, inUp, aluA, alu, aluVal, flagState, condA, X86.cond, Val.eval, Option.bind, Option.map,
    BitVec.reduceToInt, Int.reduceAdd, Int.reduceSub, Int.reduceNeg, Nat.reduceAdd, Nat.reduceBEq, ite_true, ite_false,
    BitVec.add_zero] at hR
  subst hR
  obtain ⟨k1, s1, hx1, H1⟩ := key _ _ rfl (by
    simp only [AllP, and_true, Out, BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod, ta8, ta16, ta24,
      decide_eq_false_iff_not]
    omega)
  -- the call of w_store4_s
  obtain ⟨k2, s2, hx2, H2⟩ := call_store4 hag hF H1 rfl (by dsimp only; decide) (by dsimp only; decide) rfl
    (by decide) rfl rfl rfl rfl rfl (by omega) (by omega) hdw
  -- the epilogue, to the return
  obtain ⟨R2, hR2, key2⟩ := absRun_gen hF code 5 H2
  have hj : jumpTo 4201997 5 = 4202002 := by decide
  simp (config := { decide := true, maxSteps := 10000000 }) only [hj, absRun, fetch, code, codeN, Word.code, List.lookup,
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
    simp only [negL, z64, movzx_setcc, sub0, bne_dec, BitVec.or_comm] <;> with_reducible rfl

/-! ## The two meet -/

set_option maxHeartbeats 4000000 in
/-- tl0c's code for w_neg_s, with the w_store4_s it calls, refines its semantics under @span, with a
frame of 160 bytes (its own 104, the five stack arguments, the return address and w_store4_s's 8), at call
depths that leave room for its two nested source calls: the generated obligation. -/
theorem refines : Gen.w_neg_s.obligation E2 := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, hspan⟩ := hpre
  match vs, hlen with
  | [d, a], _ =>
  have hvd := hspan (0, 32) (by simp) (by simp)
  have hva := hspan (1, 32) (by simp) (by simp)
  dsimp only [List.getElem_cons_zero, List.getElem_cons_succ] at hvd hva
  obtain ⟨hvald, hwd⟩ := hvd
  obtain ⟨hvala, hwa⟩ := hva
  have ad := Word.arena_of_valid s d.toNat 32 (by decide) hvald
  have aa := Word.arena_of_valid s a.toNat 32 (by decide) hvala
  obtain ⟨c, s', hev, hc, hm⟩ := src s d a ad.1 aa.2.1 aa.2.2 ad.2.1 ad.2.2 (by omega) (by omega) (by omega)
  refine ⟨⟨c, s', hev⟩, ?_⟩
  intro v s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := Word.EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨hK, hhi, hdis⟩ := hst
  simp only [List.length_cons, List.length_nil] at hhi hdis
  have hda := hdis a.toNat 32 hvala
  have hdd := hdis d.toNat 32 hvald
  simp only [Args, List.length_cons, List.length_nil, Nat.reduceAdd] at hargs
  have g0 := hargs 0 (by decide)
  have g1 := hargs 1 (by decide)
  simp only [argReg] at g0 g1
  have hrip : ms.rip = 4201710 := (Option.some.inj hstart).symm
  obtain ⟨n, ms', hex, hR⟩ := run ms ra a d ⟨hK, by omega⟩ g1 g0 hrip hret hra2 hda hdd hwa hwd
  refine ⟨n, ms', hex, ?_⟩
  rw [hc, hm, ← hmem]
  exact hR

/-! The obligation's environment holds the generated file's source text: the copy the parser
reads for it (Tl0/WordNegAst.lean, whose #guard checks the reading) has it verbatim. -/
#guard (Tl0.Examples.wordNegSrc.splitOn Gen.w_neg_s.source).length == 2

end Tl0.X86.Neg

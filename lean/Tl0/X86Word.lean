/-
  tl0c's x86-64 code for exec/word.tl's w_store4_s refines its tl0
  semantics: Tl0.X86.Gen.w_store4_s.obligation (the statement
  scripts/tl0tv.sh --lean generated from the code tl0tv validated), proved
  for the program of Tl0/WordAddAst.lean (the parser's reading of
  word.tl's w_store4, w_store4_s, w_add_c and w_add_c_s).

  Three parts: the source call ends normally and stores the four limbs
  (src); the machine code, run from any entry state that passes the
  arguments by tl0c's convention, returns with rax = 0, rbp and the other
  callee-saved registers back, and the same four stores outside its 8-byte
  frame (run); and the two meet (refines).
-/
import Tl0.WordAdd
import Tl0.X86Gen.w_store4_s

namespace Tl0.X86.Word
open Tl0 Tl0.X86 Tl0.Examples

/-! ## Arithmetic and memory lemmas -/

theorem toNat_add_lt (a : Word) (k : Nat) (h : a.toNat + k < 2 ^ 64) :
    (a + BitVec.ofNat 64 k).toNat = a.toNat + k := by
  simp only [BitVec.toNat_add, BitVec.toNat_ofNat]; omega

theorem rd_eq (m : Mem) (a b : Nat) (v : Word) (h : a = b) : (m.write64 a v).read64 b = v := by
  subst h; exact Mem.read64_write64_same m a v

theorem rd_far (m : Mem) (a b : Nat) (v : Word) (h : a + 8 ≤ b ∨ b + 8 ≤ a) :
    (m.write64 a v).read64 b = m.read64 b :=
  Mem.read64_write64_far m a b v h

theorem dec_false (p : Prop) [Decidable p] (h : ¬ p) : decide p = false := decide_eq_false h
theorem dec_true (p : Prop) [Decidable p] (h : p) : decide p = true := decide_eq_true h
theorem beq_false (a b : Nat) (h : a ≠ b) : (a == b) = false := by simp [h]

/-- Pointwise, a write at the same address keeps two memories that agree at x agreeing. -/
theorem w_congr (m m' : Mem) (a a' x : Nat) (v : Word) (ha : a = a') (h : m x = m' x) :
    (m.write64 a v) x = (m'.write64 a' v) x := by
  subst ha
  simp only [Mem.write64, Mem.set]
  split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;>
    split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> exact h

/-- A write leaves the bytes outside its 8. -/
theorem w_far (m : Mem) (a x : Nat) (v : Word) (h : x < a ∨ a + 8 ≤ x) : (m.write64 a v) x = m x := by
  simp only [Mem.write64, Mem.set]
  repeat (rw [if_neg (by omega)])

/-! ## The source: the call ends normally and makes the four stores -/

/-- The memory after w_store4_s(d, l0, l1, l2, l3). -/
def stores (m : Mem) (d : Nat) (l0 l1 l2 l3 : Word) : Mem :=
  (((m.write64 d l0).write64 (d + 8) l1).write64 (d + 16) l2).write64 (d + 24) l3

set_option maxHeartbeats 4000000 in
set_option maxRecDepth 100000 in
theorem src (s : State) (d l0 l1 l2 l3 : Word)
    (hc : s.arenaCur ≠ 0) (hd1 : E0.arenaBase ≤ d.toNat) (hd2 : d.toNat + 32 ≤ s.arenaCur)
    (hw : d.toNat + 32 < 2 ^ 64) (hdep : s.depth + 1 ≤ maxDepth) :
    ∃ c s', EvC E0 "w_store4_s" [d, l0, l1, l2, l3] s c s' ∧ c = 0 ∧
      s'.mem = stores s.mem d.toNat l0 l1 l2 l3 := by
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
    simp only [stores, td8, td16, td24]

/-- Two normal ends of the same call agree. -/
theorem EvC.det {E : Env} {f : String} {vs : List Word} {s s' s'' : State} {v v' : Word}
    (h1 : EvC E f vs s v s') (h2 : EvC E f vs s v' s'') : v = v' ∧ s' = s'' := by
  obtain ⟨g1, h1⟩ := h1
  obtain ⟨g2, h2⟩ := h2
  have a := callFn_le E (Nat.le_max_left g1 g2) h1
  have b := callFn_le E (Nat.le_max_right g1 g2) h2
  rw [a] at b
  cases b
  exact ⟨rfl, rfl⟩

/-! ## The machine: the code returns with the same stores -/

def code : Code := [(4198698, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4198699, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4198702, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x0000000000000000#64, 7),
 (4198709, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0x0000000000000028#64), 7),
 (4198716, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000030#64), 7),
 (4198723, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 0 0x0000000000000000#64) 1, 3),
 (4198726, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000030#64), 7),
 (4198733, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000008#64, 6),
 (4198739, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-4202), 6),
 (4198745, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0x0000000000000020#64), 7),
 (4198752, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 0 0x0000000000000000#64) 1, 3),
 (4198755, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000030#64), 7),
 (4198762, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000010#64, 6),
 (4198768, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-4231), 6),
 (4198774, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0x0000000000000018#64), 7),
 (4198781, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 0 0x0000000000000000#64) 1, 3),
 (4198784, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000030#64), 7),
 (4198791, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.add) (Tl0.X86.Operand.reg 0) 0x0000000000000018#64, 6),
 (4198797, Tl0.X86.Insn.jcc (Tl0.X86.Cond.b) (-4260), 6),
 (4198803, Tl0.X86.Insn.movRM 1 (Tl0.X86.Operand.mem 5 0x0000000000000010#64), 7),
 (4198810, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 0 0x0000000000000000#64) 1, 3),
 (4198813, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4198818, Tl0.X86.Insn.jmp 5, 5),
 (4198823, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4198828, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4198831, Tl0.X86.Insn.pop 5, 1),
 (4198832, Tl0.X86.Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_store4_s.seg] = some code := by decide

/-- One step of a run toward a goal about where it ends. -/
theorem step_goal {c : Code} {n : Nat} {s s' : MState} {i : Insn} {len : Nat} {Q : MState → Prop}
    (hf : fetch c s.rip = some (i, len)) (hs : step i (s.rip + len) s = some s')
    (h : ∃ ms', exec c n s' = some ms' ∧ Q ms') : ∃ ms', exec c (n + 1) s = some ms' ∧ Q ms' := by
  simp only [exec, hf, hs]; exact h

/-- The epilogue (mov rsp, rbp; pop rbp; ret) from any state at its first byte, toward a goal. -/
theorem tail_goal {s : MState} {R rb : Word} {ra : Nat} {Q : MState → Prop}
    (hrip : s.rip = 4198828) (hR : s.regs 5 = R) (hm1 : s.mem.read64 R.toNat = rb)
    (hm2 : s.mem.read64 (R + 8).toNat = BitVec.ofNat 64 ra) (hra2 : ra < 2 ^ 64)
    (hQ : ∀ s' : MState, s'.rip = ra → s'.mem = s.mem → s'.regs rsp = R + 8 + 8 → s'.regs rbp = rb →
      (∀ r, r ≠ rsp → r ≠ rbp → s'.regs r = s.regs r) → Q s') :
    ∃ ms', exec code 3 s = some ms' ∧ Q ms' := by
  refine ⟨?w, ?e, ?q⟩
  case e =>
    simp only [exec, fetch, code, List.lookup, hrip, Nat.reduceBEq, Nat.reduceAdd, step, MState.set, readOp, writeOp,
      rsp, rbp, Fin.isValue, Fin.reduceEq, reduceIte, ite_true, ite_false, hR, hm1, hm2]
    rfl
  case q =>
    apply hQ
    · simp only [BitVec.toNat_ofNat, Nat.reducePow]; omega
    · rfl
    · simp (config := { decide := true }) only [ite_true, ite_false]
    · simp (config := { decide := true }) only [ite_true, ite_false]
    · intro r h4 h5
      simp only [rsp, rbp] at h4 h5
      simp only [h4, h5, ite_false]

set_option maxHeartbeats 16000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (d l0 l1 l2 l3 : Word)
    (hrip : ms.rip = 4198698) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 8 ≤ sp) (hsp2 : sp + 48 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ∀ x, x = sp → ms.mem.read64 x = BitVec.ofNat 64 ra)
    (h1 : ∀ x, x = sp + 8 → ms.mem.read64 x = l3) (h2 : ∀ x, x = sp + 16 → ms.mem.read64 x = l2)
    (h3 : ∀ x, x = sp + 24 → ms.mem.read64 x = l1) (h4 : ∀ x, x = sp + 32 → ms.mem.read64 x = l0)
    (h5 : ∀ x, x = sp + 40 → ms.mem.read64 x = d)
    (hd : d.toNat + 32 ≤ sp - 8 ∨ sp + 48 ≤ d.toNat) (hw : d.toNat + 32 < 2 ^ 64) :
    ∃ ms', exec code 26 ms = some ms' ∧ ms'.rip = ra ∧ ms'.regs rax = 0 ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, r ≠ rax → r ≠ rcx → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ x, ¬ (sp - 8 ≤ x ∧ x < sp) → ms'.mem x = stores ms.mem d.toNat l0 l1 l2 l3 x := by
  -- one instruction a round: fetch it (rfl on the literal code), run it and
  -- normalise the state it leaves, so every step starts from a small term
  apply step_goal
  · rw [hrip]; rfl
  · simp (config := { maxSteps := 4000000 }) (disch := omega) only [step, MState.set, push64,
        readOp, writeOp, alu, X86.cond, ea, hsp, hrip, rsp, rbp, rax, rcx, Fin.isValue, Fin.reduceEq, reduceIte, Nat.reduceAdd, Nat.reduceSub, Nat.reduceMul, Nat.reduceMod,
        Nat.reducePow, BitVec.reduceToNat, ite_true,
        ite_false, BitVec.toNat_add, BitVec.toNat_sub, BitVec.toNat_ofNat, BitVec.sub_zero,
        BitVec.add_zero, Nat.add_zero, Nat.zero_add, Nat.mod_eq_of_lt, rd_eq, rd_far, hra, h1, h2, h3, h4, h5,
        dec_false, dec_true, Bool.not_false, Bool.not_true, Bool.false_eq_true, Bool.and_false, Bool.false_and,
        Bool.or_false, jumpTo, Option.some.injEq]
    try rfl
  iterate 22
    apply step_goal
    · rfl
    · simp (config := { maxSteps := 4000000 }) (disch := omega) only [step, MState.set, push64,
        readOp, writeOp, alu, X86.cond, ea, hsp, hrip, rsp, rbp, rax, rcx, Fin.isValue, Fin.reduceEq, reduceIte, Nat.reduceAdd, Nat.reduceSub, Nat.reduceMul, Nat.reduceMod,
        Nat.reducePow, BitVec.reduceToNat, ite_true,
        ite_false, BitVec.toNat_add, BitVec.toNat_sub, BitVec.toNat_ofNat, BitVec.sub_zero,
        BitVec.add_zero, Nat.add_zero, Nat.zero_add, Nat.mod_eq_of_lt, rd_eq, rd_far, hra, h1, h2, h3, h4, h5,
        dec_false, dec_true, Bool.not_false, Bool.not_true, Bool.false_eq_true, Bool.and_false, Bool.false_and,
        Bool.or_false, jumpTo, Option.some.injEq]
      try rfl
  apply tail_goal
  · rfl
  · rfl
  · rfl
  · simp (config := { maxSteps := 400000 }) (disch := omega) only [ MState.set, push64,
        readOp, writeOp, alu, X86.cond, ea, hsp, hrip, rsp, rbp, rax, rcx, Fin.isValue, Fin.reduceEq, reduceIte, Nat.reduceAdd, Nat.reduceSub, Nat.reduceMul, Nat.reduceMod,
        Nat.reducePow, BitVec.reduceToNat, ite_true,
        ite_false, BitVec.toNat_add, BitVec.toNat_sub, BitVec.toNat_ofNat, BitVec.sub_zero,
        BitVec.add_zero, Nat.add_zero, Nat.zero_add, Nat.mod_eq_of_lt, rd_eq, rd_far, hra, h1, h2, h3, h4, h5,
        dec_false, dec_true, Bool.not_false, Bool.not_true, Bool.false_eq_true, Bool.and_false, Bool.false_and,
        Bool.or_false, jumpTo, Option.some.injEq]
    rfl
  · exact hra2
  · intro s' q0 q1 q2 q3 q4
    refine ⟨q0, ?_, ?_, ?_, ?_⟩
    · rw [q4 rax (by decide) (by decide)]
      simp (config := { decide := true }) only [ite_true, ite_false]
    · rw [q2]
      simp (config := { maxSteps := 400000 }) (disch := omega) only [step, MState.set, push64,
        readOp, writeOp, alu, X86.cond, ea, hsp, hrip, rsp, rbp, rax, rcx, Fin.isValue, Fin.reduceEq, reduceIte, Nat.reduceAdd, Nat.reduceSub, Nat.reduceMul, Nat.reduceMod,
        Nat.reducePow, BitVec.reduceToNat, ite_true,
        ite_false, BitVec.toNat_add, BitVec.toNat_sub, BitVec.toNat_ofNat, BitVec.sub_zero,
        BitVec.add_zero, Nat.add_zero, Nat.zero_add, Nat.mod_eq_of_lt, rd_eq, rd_far, hra, h1, h2, h3, h4, h5,
        dec_false, dec_true, Bool.not_false, Bool.not_true, Bool.false_eq_true, Bool.and_false, Bool.false_and,
        Bool.or_false, jumpTo, Option.some.injEq]
      try bv_omega
    · intro r h0 h1 h4
      by_cases h5 : r = rbp
      · subst h5
        rw [q3]
        simp (config := { maxSteps := 400000 }) (disch := omega) only [step, MState.set, push64,
        readOp, writeOp, alu, X86.cond, ea, hsp, hrip, rsp, rbp, rax, rcx, Fin.isValue, Fin.reduceEq, reduceIte, Nat.reduceAdd, Nat.reduceSub, Nat.reduceMul, Nat.reduceMod,
        Nat.reducePow, BitVec.reduceToNat, ite_true,
        ite_false, BitVec.toNat_add, BitVec.toNat_sub, BitVec.toNat_ofNat, BitVec.sub_zero,
        BitVec.add_zero, Nat.add_zero, Nat.zero_add, Nat.mod_eq_of_lt, rd_eq, rd_far, hra, h1, h2, h3, h4, h5,
        dec_false, dec_true, Bool.not_false, Bool.not_true, Bool.false_eq_true, Bool.and_false, Bool.false_and,
        Bool.or_false, jumpTo, Option.some.injEq]
      · rw [q4 r h4 h5]
        simp only [rax, rcx, rsp, rbp] at h0 h1 h4 h5
        simp only [h0, h1, h4, h5, ite_false]
    · intro x hx
      rw [q1]
      simp only [stores]
      apply w_congr _ _ _ _ _ _ (by omega)
      apply w_congr _ _ _ _ _ _ (by omega)
      apply w_congr _ _ _ _ _ _ (by omega)
      apply w_congr _ _ _ _ _ _ (by omega)
      exact w_far _ _ _ _ (by omega)

/-! ## The two meet -/

/-- A span valid in E0 (no globals) lies in the arena's handed-out part. -/
theorem arena_of_valid (s : State) (a n : Nat) (hn : 0 < n) (h : E0.valid s a n = true) :
    s.arenaCur ≠ 0 ∧ E0.arenaBase ≤ a ∧ a + n ≤ s.arenaCur := by
  unfold Env.valid at h
  have hE : E0.dataEnd = dataBase := rfl
  rw [hE] at h
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, bne_iff_ne, ne_eq] at h
  rcases h with h | h
  · omega
  · refine ⟨?_, ?_, ?_⟩ <;> omega

set_option maxHeartbeats 4000000 in
/-- tl0c's code for w_store4_s refines its semantics (the generated obligation). -/
theorem refines : Gen.w_store4_s.obligation E0 := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, hspan⟩ := hpre
  match vs, hlen with
  | [d, l0, l1, l2, l3], _ =>
  have hv := hspan (0, 32) (by simp) (by simp)
  dsimp only [List.getElem_cons_zero] at hv
  obtain ⟨hval, hw⟩ := hv
  have harena := arena_of_valid s d.toNat 32 (by decide) hval
  obtain ⟨c, s', hev, hc, hm⟩ := src s d l0 l1 l2 l3 harena.1 harena.2.1 harena.2.2 hw (by omega)
  refine ⟨⟨c, s', hev⟩, ?_⟩
  intro v s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det hev hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, hdis⟩ := hst
  simp only [hspN] at hK hhi hdis hret ⊢
  have hd := hdis d.toNat 32 hval
  simp only [Disjoint, List.length_cons, List.length_nil] at hd hhi
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := by
    apply BitVec.eq_of_toNat_eq; rw [BitVec.toNat_ofNat, hspN]; omega
  have ha : ∀ k (h : k < 5), ms.mem.read64 (sp + 8 * (5 - k)) = [d, l0, l1, l2, l3][k] := by
    intro k h
    have := hargs
    simp only [Args, List.length_cons, List.length_nil, hspN] at this
    exact this k h
  have hrip : ms.rip = 4198698 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq, Gen.w_store4_s.seg] at hstart
    exact hstart.symm
  obtain ⟨ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ := run ms sp ra d l0 l1 l2 l3 hrip hsp (by omega) (by omega) hra2
    (fun x hx => by rw [hx]; exact hret)
    (fun x hx => by rw [hx]; exact ha 4 (by decide))
    (fun x hx => by rw [hx]; exact ha 3 (by decide))
    (fun x hx => by rw [hx]; exact ha 2 (by decide))
    (fun x hx => by rw [hx]; exact ha 1 (by decide))
    (fun x hx => by rw [hx]; exact ha 0 (by decide))
    (by omega) (by omega)
  refine ⟨26, ms', hex, hrip', ?_, hrsp, ?_, ?_⟩
  · rw [hrax, hc]
  · intro r hs h4
    exact hregs r (fun h => hs (Or.inl h)) (fun h => hs (Or.inr (Or.inl h))) h4
  · intro x hx
    rw [hspN] at hx
    rw [hmem' x hx, hm, hmem]

/-! The obligation's environment holds the generated file's source text, as the parser reads it. -/
#guard (match Parse.program Gen.w_store4_s.source with
  | .ok p => p.fns == wordAdd.fns.filter (·.name == "w_store4_s")
  | .error _ => false)

end Tl0.X86.Word

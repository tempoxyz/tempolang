/-
  tl0c's x86-64 code for exec/word.tl's bit functions refines their tl0
  semantics: each Tl0.X86.Gen.NAME.obligation (scripts/tl0tv.sh --lean),
  proved for the program of the parser's reading of NAME (and what NAME
  calls in the source; tl0c inlines it).

  Each proof has three parts: the source call ends normally with the
  function's value and the caller's state (src, by running the evaluator);
  the machine code, from any entry state that passes the arguments by
  tl0c's convention, returns with the same value in rax, rsp and the
  callee-saved registers back and memory unchanged outside its frame (run,
  one instruction a step with x86_go, splitting at each conditional jump);
  and the two meet (refines).
-/
import Tl0.Logic
import Tl0.Parse
import Tl0.X86Gen.w_pick

namespace Tl0.X86.Bit
open Tl0 Tl0.X86

/-! ## Running the machine toward a goal -/

theorem run_step {c : Code} {s s' : MState} {i : Insn} {len : Nat} {Q : MState → Prop}
    (hf : fetch c s.rip = some (i, len)) (hs : step i (s.rip + len) s = some s')
    (h : ∃ n ms', exec c n s' = some ms' ∧ Q ms') : ∃ n ms', exec c n s = some ms' ∧ Q ms' := by
  obtain ⟨n, ms', h1, h2⟩ := h
  exact ⟨n + 1, ms', by simp only [exec, hf, hs]; exact h1, h2⟩

theorem run_done {c : Code} {s : MState} {Q : MState → Prop} (h : Q s) :
    ∃ n ms', exec c n s = some ms' ∧ Q ms' := ⟨0, s, rfl, h⟩

theorem rd_eq (m : Mem) (a b : Nat) (v : Word) (h : a = b) : (m.write64 a v).read64 b = v := by
  subst h; exact Mem.read64_write64_same m a v

theorem rd_far (m : Mem) (a b : Nat) (v : Word) (h : a + 8 ≤ b ∨ b + 8 ≤ a) :
    (m.write64 a v).read64 b = m.read64 b :=
  Mem.read64_write64_far m a b v h

theorem dec_false (p : Prop) [Decidable p] (h : ¬ p) : decide p = false := decide_eq_false h
theorem dec_true (p : Prop) [Decidable p] (h : p) : decide p = true := decide_eq_true h

/-- A write leaves the bytes outside its 8. -/
theorem w_far (m : Mem) (a x : Nat) (v : Word) (h : x < a ∨ a + 8 ≤ x) : (m.write64 a v) x = m x := by
  simp only [Mem.write64, Mem.set]
  repeat (rw [ite_eq_right_iff.mpr (fun h => absurd h (by omega))])

/-- One instruction's meaning, normalised: the model's equations, register
names, address arithmetic (no wrap, discharged by omega) and the memory
lemmas, with every hypothesis. -/
macro "x86_simp" : tactic => `(tactic| simp (config := { maxSteps := 4000000 }) (disch := omega) only [step,
    MState.set, push64, readOp, writeOp, alu, X86.cond, ea, rsp, rbp, rax, rcx, rdx, rbx, rsi, rdi, Fin.isValue,
    Fin.reduceEq, reduceIte, Nat.reduceAdd, Nat.reduceSub, Nat.reduceMul, Nat.reduceMod, Nat.reducePow,
    BitVec.reduceToNat, ite_true, ite_false, BitVec.toNat_add, BitVec.toNat_sub, BitVec.toNat_ofNat,
    BitVec.sub_zero, BitVec.add_zero, Nat.add_zero, Nat.zero_add, Nat.mod_eq_of_lt, rd_eq, rd_far, dec_false,
    dec_true, Bool.not_false, Bool.not_true, Bool.false_eq_true, Bool.and_false, Bool.false_and, Bool.or_false,
    Bool.and_true, Bool.true_and, Bool.or_true, Bool.not_eq_true', decide_eq_true_eq, decide_eq_false_iff_not,
    jumpTo, Option.some.injEq, *])

/-- Runs one instruction (fetched by rfl from the literal code) or splits on
the branch a conditional jump left in the state. -/
macro "x86_go" : tactic => `(tactic| first
  | (apply run_step (by first | rfl | (simp only [*]; rfl)) (by x86_simp; try rfl))
  | split)

/-- Runs a source call by simp: the evaluator's equations, the program's
definitions given, and every hypothesis. -/
syntax "src_simp" "[" Lean.Parser.Tactic.simpLemma,* "]" : tactic
macro_rules
  | `(tactic| src_simp [$xs,*]) => `(tactic| simp [callFn, Env.fn?, execStmts, execStmt, evalExpr,
      lookupLocal, binop, bool, R.scope, R.leave, Flow.value, $xs,*, *])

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


/-! ## w_pick -/

namespace Pick

def prog : Program :=
{ globals := [],
  fns := [{ name := "w_pick",
            params := ["l0", "l1", "l2", "l3", "fill", "i"],
            body := [Tl0.Stmt.ite
                       (Tl0.Expr.bin (Tl0.BinOp.eq) (Tl0.Expr.var "i") (Tl0.Expr.num 0x0000000000000000#64))
                       [Tl0.Stmt.ret (some (Tl0.Expr.var "l0"))]
                       [],
                     Tl0.Stmt.ite
                       (Tl0.Expr.bin (Tl0.BinOp.eq) (Tl0.Expr.var "i") (Tl0.Expr.num 0x0000000000000001#64))
                       [Tl0.Stmt.ret (some (Tl0.Expr.var "l1"))]
                       [],
                     Tl0.Stmt.ite
                       (Tl0.Expr.bin (Tl0.BinOp.eq) (Tl0.Expr.var "i") (Tl0.Expr.num 0x0000000000000002#64))
                       [Tl0.Stmt.ret (some (Tl0.Expr.var "l2"))]
                       [],
                     Tl0.Stmt.ite
                       (Tl0.Expr.bin (Tl0.BinOp.eq) (Tl0.Expr.var "i") (Tl0.Expr.num 0x0000000000000003#64))
                       [Tl0.Stmt.ret (some (Tl0.Expr.var "l3"))]
                       [],
                     Tl0.Stmt.ret (some (Tl0.Expr.var "fill"))] }] }

def E1 : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

def pick (l0 l1 l2 l3 fill i : Word) : Word :=
  if i = 0#64 then l0 else if i = 1#64 then l1 else if i = 2#64 then l2 else if i = 3#64 then l3 else fill

set_option maxHeartbeats 4000000 in
theorem src (s : State) (l0 l1 l2 l3 fill i : Word) (hd : s.depth + 1 ≤ maxDepth) :
    callFn E1 20 "w_pick" [l0, l1, l2, l3, fill, i] s = .ok (pick l0 l1 l2 l3 fill i) s := by
  have hd' : ¬ s.depth + 1 > maxDepth := by omega
  unfold pick
  by_cases h0 : i = 0#64
  · subst h0; src_simp [E1, prog]
  by_cases h1 : i = 1#64
  · subst h1; src_simp [E1, prog]
  by_cases h2 : i = 2#64
  · subst h2; src_simp [E1, prog]
  by_cases h3 : i = 3#64
  · subst h3; src_simp [E1, prog]
  src_simp [E1, prog]


/-! ## The machine -/

def code : Code := [(4215914, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4215915, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4215918, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x0000000000000000#64, 7),
 (4215925,
  Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0x0000000000000010#64) 0x0000000000000000#64,
  11),
 (4215936, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ne) 12, 6),
 (4215942, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000038#64), 7),
 (4215949, Tl0.X86.Insn.jmp 104, 5),
 (4215954,
  Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0x0000000000000010#64) 0x0000000000000001#64,
  11),
 (4215965, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ne) 12, 6),
 (4215971, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000030#64), 7),
 (4215978, Tl0.X86.Insn.jmp 75, 5),
 (4215983,
  Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0x0000000000000010#64) 0x0000000000000002#64,
  11),
 (4215994, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ne) 12, 6),
 (4216000, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000028#64), 7),
 (4216007, Tl0.X86.Insn.jmp 46, 5),
 (4216012,
  Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.mem 5 0x0000000000000010#64) 0x0000000000000003#64,
  11),
 (4216023, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ne) 12, 6),
 (4216029, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000020#64), 7),
 (4216036, Tl0.X86.Insn.jmp 17, 5),
 (4216041, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0x0000000000000018#64), 7),
 (4216048, Tl0.X86.Insn.jmp 5, 5),
 (4216053, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4216058, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4216061, Tl0.X86.Insn.pop 5, 1),
 (4216062, Tl0.X86.Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_pick.seg] = some code := by decide

set_option maxHeartbeats 16000000 in
set_option maxRecDepth 100000 in
theorem run (ms : MState) (sp ra : Nat) (l0 l1 l2 l3 fill i : Word)
    (hrip : ms.rip = 4215914) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 8 ≤ sp) (hsp2 : sp + 56 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ∀ x, x = sp → ms.mem.read64 x = BitVec.ofNat 64 ra)
    (h0 : ∀ x, x = sp + 48 → ms.mem.read64 x = l0) (h1 : ∀ x, x = sp + 40 → ms.mem.read64 x = l1)
    (h2 : ∀ x, x = sp + 32 → ms.mem.read64 x = l2) (h3 : ∀ x, x = sp + 24 → ms.mem.read64 x = l3)
    (h4 : ∀ x, x = sp + 16 → ms.mem.read64 x = fill) (h5 : ∀ x, x = sp + 8 → ms.mem.read64 x = i) :
    ∃ n ms', exec code n ms = some ms' ∧ ms'.rip = ra ∧ ms'.regs rax = pick l0 l1 l2 l3 fill i ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, r ≠ rax → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ x, ¬ (sp - 8 ≤ x ∧ x < sp) → ms'.mem x = ms.mem x := by
  repeat' x86_go
  all_goals
    apply run_done
    refine ⟨rfl, ?_, ?_, ?_, ?_⟩
    · dsimp only
      simp only [pick, rax, Fin.isValue, Fin.reduceEq, ite_true, ite_false]
      repeat' split
      all_goals first | rfl | bv_omega
    · dsimp only
      simp only [rsp, hsp, Fin.isValue, ite_true]
      bv_omega
    · intro r hr1 hr2
      simp only [rax, rsp] at hr1 hr2
      dsimp only
      simp only [hr1, hr2, ite_false]
      repeat' split
      all_goals simp_all
    · intro x hx
      dsimp only
      rw [w_far _ _ _ _ (by omega)]


set_option maxHeartbeats 4000000 in
/-- tl0c's code for w_pick refines its semantics (the generated obligation). -/
theorem refines : Gen.w_pick.obligation E1 := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, _⟩ := hpre
  match vs, hlen with
  | [l0, l1, l2, l3, fill, i], _ =>
  have hsrc := src s l0 l1 l2 l3 fill i (by omega)
  refine ⟨⟨_, _, 20, hsrc⟩, ?_⟩
  intro v s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det ⟨20, hsrc⟩ hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, _⟩ := hst
  simp only [hspN, List.length_cons, List.length_nil] at hK hhi hret ⊢
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := by
    apply BitVec.eq_of_toNat_eq; rw [BitVec.toNat_ofNat, hspN]; omega
  have ha : ∀ k (h : k < 6), ms.mem.read64 (sp + 8 * (6 - k)) = [l0, l1, l2, l3, fill, i][k] := by
    intro k h
    have := hargs
    simp only [Args, List.length_cons, List.length_nil, hspN] at this
    exact this k h
  have hrip : ms.rip = 4215914 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq, Gen.w_pick.seg] at hstart
    exact hstart.symm
  obtain ⟨n, ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ := run ms sp ra l0 l1 l2 l3 fill i hrip hsp
    (by omega) (by omega) hra2
    (fun x hx => by rw [hx]; exact hret)
    (fun x hx => by rw [hx]; exact ha 0 (by decide))
    (fun x hx => by rw [hx]; exact ha 1 (by decide))
    (fun x hx => by rw [hx]; exact ha 2 (by decide))
    (fun x hx => by rw [hx]; exact ha 3 (by decide))
    (fun x hx => by rw [hx]; exact ha 4 (by decide))
    (fun x hx => by rw [hx]; exact ha 5 (by decide))
  refine ⟨n, ms', hex, hrip', hrax, hrsp, ?_, ?_⟩
  · intro r hs h4
    exact hregs r (fun h => hs (Or.inl h)) h4
  · intro x hx
    rw [hspN] at hx
    rw [hmem' x hx, hmem]

/-! The obligation's environment holds the generated file's source text, as the parser reads it. -/
#guard (match Parse.program Gen.w_pick.source with
  | .ok p => p.fns == prog.fns
  | .error _ => false)

end Pick

end Tl0.X86.Bit

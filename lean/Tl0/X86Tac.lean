/-
  Shared lemmas and tactics for proofs that tl0c's code refines its tl0
  semantics (Tl0.X86.Refines): memory facts, running one instruction at a
  time toward a goal about where the run ends, and the source side of a
  leaf's call in any environment that holds the function.
-/
import Tl0.X86

namespace Tl0.X86.Tac
open Tl0 Tl0.X86

/-! ## Arithmetic and memory -/

theorem toNat_add_lt (a : Word) (k : Nat) (h : a.toNat + k < 2 ^ 64) :
    (a + BitVec.ofNat 64 k).toNat = a.toNat + k := by
  simp only [BitVec.toNat_add, BitVec.toNat_ofNat]; omega

theorem rd_eq (m : Mem) (a b : Nat) (v : Word) (h : a = b) : (m.write64 a v).read64 b = v := by
  subst h; exact Mem.read64_write64_same m a v

theorem rd_far (m : Mem) (a b : Nat) (v : Word) (h : a + 8 ≤ b ∨ b + 8 ≤ a) :
    (m.write64 a v).read64 b = m.read64 b :=
  Mem.read64_write64_far m a b v h

/-- An address below a register's value, as toNat of a wrapping sum: the
difference (simp normal form for x86_simp; side conditions by omega). -/
theorem wrap_l (c x : Nat) (h1 : c < 18446744073709551616) (h2 : 18446744073709551616 ≤ c + x)
    (h3 : x < 18446744073709551616) : (c + x) % 18446744073709551616 = x - (18446744073709551616 - c) := by
  omega

theorem wrap_r (x c : Nat) (h1 : c < 18446744073709551616) (h2 : 18446744073709551616 ≤ x + c)
    (h3 : x < 18446744073709551616) : (x + c) % 18446744073709551616 = x - (18446744073709551616 - c) := by
  omega

/-- A negative displacement as a subtraction. tl0c's frame slots sit below
rbp, and the code states their displacements as negations (-8#64) rather
than as literals of 2^63 and up, which simp does not get through. -/
theorem add_neg_sub (x y : Word) : x + -y = x - y := by rw [BitVec.sub_eq_add_neg]

/-- A register written twice: the later write shadows the earlier (keeps
the register file a short chain of ifs as the run goes on). -/
theorem ite_shadow1 {α : Sort _} (c : Prop) [Decidable c] (a b e : α) :
    (if c then a else if c then b else e) = (if c then a else e) := by
  by_cases h : c <;> simp [h]

theorem ite_shadow2 {α : Sort _} (c d : Prop) [Decidable c] [Decidable d] (a b e1 e2 : α) :
    (if c then a else if d then b else if c then e1 else e2) = (if c then a else if d then b else e2) := by
  by_cases h : c <;> simp [h]

theorem ite_shadow3 {α : Sort _} (c d f : Prop) [Decidable c] [Decidable d] [Decidable f] (a b g e1 e2 : α) :
    (if c then a else if d then b else if f then g else if c then e1 else e2) =
      (if c then a else if d then b else if f then g else e2) := by
  by_cases h : c <;> simp [h]

theorem dec_false (p : Prop) [Decidable p] (h : ¬ p) : decide p = false := decide_eq_false h
theorem dec_true (p : Prop) [Decidable p] (h : p) : decide p = true := decide_eq_true h

/-- Pointwise, a write at the same address keeps two memories that agree at x agreeing. -/
theorem w_congr (m m' : Mem) (a a' x : Nat) (v : Word) (ha : a = a') (h : m x = m' x) :
    (m.write64 a v) x = (m'.write64 a' v) x := by
  subst ha
  simp only [Mem.write64, Mem.set]
  split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;>
    split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> exact h

/-- Pointwise, writes of equal values at equal addresses keep two memories that agree at x agreeing. -/
theorem w_congr2 (m m' : Mem) (a a' x : Nat) (v v' : Word) (ha : a = a') (hv : v = v') (h : m x = m' x) :
    (m.write64 a v) x = (m'.write64 a' v') x := by
  subst hv
  exact w_congr m m' a a' x v ha h

/-- A write leaves the bytes outside its 8. -/
theorem w_far (m : Mem) (a x : Nat) (v : Word) (h : x < a ∨ a + 8 ≤ x) : (m.write64 a v) x = m x := by
  simp only [Mem.write64, Mem.set]
  repeat (rw [if_neg (by omega)])

/-- A write to the left of x or to the right of it leaves x's byte. -/
theorem w_far_mem (m m' : Mem) (a x : Nat) (v : Word) (h : x < a ∨ a + 8 ≤ x) (h' : m x = m' x) :
    (m.write64 a v) x = m' x := by
  rw [w_far m a x v h, h']

/-- A span inside a valid one is valid. -/
theorem valid_sub {E : Env} {s : State} {a n b m : Nat} (h : E.valid s a n = true) (h1 : a ≤ b)
    (h2 : b + m ≤ a + n) : E.valid s b m = true := by
  unfold Env.valid at h ⊢
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, bne_iff_ne, ne_eq] at h ⊢
  omega

/-! ## Calls -/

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

/-! ## Runs -/

/-- One step of a run toward a goal about where it ends. -/
theorem step_goal {c : Code} {n : Nat} {s s' : MState} {i : Insn} {len : Nat} {Q : MState → Prop}
    (hf : fetch c s.rip = some (i, len)) (hs : step i (s.rip + len) s = some s')
    (h : ∃ ms', exec c n s' = some ms' ∧ Q ms') : ∃ ms', exec c (n + 1) s = some ms' ∧ Q ms' := by
  simp only [exec, hf, hs]; exact h

/-- The run ends where rip leaves the code. -/
theorem done_goal {c : Code} {s : MState} {Q : MState → Prop} (hf : fetch c s.rip = none) (h : Q s) :
    ∃ ms', exec c 1 s = some ms' ∧ Q ms' := by
  simp only [exec, hf]; exact ⟨s, rfl, h⟩

/-- A run of a word's argument: rsp's value as a number below 2^64. -/
theorem rsp_ofNat (ms : MState) (sp : Nat) (h : (ms.regs rsp).toNat = sp) :
    ms.regs rsp = BitVec.ofNat 64 sp := by
  apply BitVec.eq_of_toNat_eq; rw [BitVec.toNat_ofNat, h]; have := (ms.regs rsp).isLt; omega

end Tl0.X86.Tac

/-- Normalise a machine state after a step: the instruction semantics, register
updates by literal register, address arithmetic (side conditions by omega), and
reads of written memory; extra lemmas (the run's hypotheses) in brackets. -/
syntax (name := x86Simp) "x86_simp" (" [" Lean.Parser.Tactic.simpLemma,* "]")? : tactic
macro_rules
  | `(tactic| x86_simp) => `(tactic| x86_simp [])
  | `(tactic| x86_simp [$ls,*]) => `(tactic|
      simp (config := { maxSteps := 4000000 }) (disch := omega) only [Tl0.X86.step, Tl0.X86.MState.set,
        Tl0.X86.push64, Tl0.X86.readOp, Tl0.X86.writeOp, Tl0.X86.alu, Tl0.X86.cond, Tl0.X86.ea, Tl0.X86.eax,
        Tl0.X86.bswapR_eq, Tl0.X86.rsp, Tl0.X86.rbp, Tl0.X86.rax, Tl0.X86.rcx, Tl0.X86.rdx, Tl0.X86.rsi,
        Tl0.X86.rdi, Fin.isValue, Fin.reduceEq, reduceIte, Nat.reduceAdd, Nat.reduceSub, Nat.reduceMul,
        Nat.reduceMod, Nat.reducePow, BitVec.reduceToNat, ite_true, ite_false, BitVec.toNat_add,
        BitVec.toNat_sub, BitVec.toNat_mul, BitVec.toNat_ofNat, BitVec.sub_zero, BitVec.add_zero,
        Nat.add_zero, Nat.zero_add, Nat.mod_eq_of_lt, Nat.sub_add_cancel, Tl0.X86.Tac.wrap_l, Tl0.X86.Tac.wrap_r, Tl0.X86.Tac.add_neg_sub, Tl0.X86.Tac.ite_shadow1, Tl0.X86.Tac.ite_shadow2, Tl0.X86.Tac.ite_shadow3, Tl0.X86.Tac.rd_eq, Tl0.X86.Tac.rd_far,
        Tl0.X86.Tac.dec_false, Tl0.X86.Tac.dec_true, Bool.not_false, Bool.not_true, Bool.false_eq_true,
        Bool.and_false, Bool.false_and, Bool.or_false, Tl0.X86.jumpTo, Option.some.injEq, $ls,*])

/-- Run one instruction toward an ∃-run goal: fetch it from the literal code
(rfl), run it and normalise the state with x86_simp. -/
syntax (name := x86Step) "x86_step" (" [" Lean.Parser.Tactic.simpLemma,* "]")? : tactic
macro_rules
  | `(tactic| x86_step) => `(tactic| x86_step [])
  | `(tactic| x86_step [$ls,*]) => `(tactic|
      (apply Tl0.X86.Tac.step_goal
       · rfl
       · x86_simp [$ls,*]
         try rfl))

/-! ## The source side: a leaf's body by the judgments' rules -/

namespace Tl0.X86.Tac
open Tl0

/-- 8 bytes in the arena's handed-out part are valid, in any environment. -/
theorem valid8 {E : Env} {st : State} {x : Nat} (h0 : st.arenaCur ≠ 0) (h1 : E.arenaBase ≤ x)
    (h2 : x + 8 ≤ st.arenaCur) : E.valid st x 8 = true := by
  simp [Env.valid, h0, h1, h2]

theorem binop_mul {s : State} {a b : Word} (h : a.toNat * b.toNat < 2 ^ 64) :
    binop .mul a b s = .ok (a * b) s := by
  simp only [binop, h, ite_true]

/-- A span valid in an environment without globals lies in the arena's handed-out part. -/
theorem arena_of_valid {E : Env} (hE : E.dataEnd = dataBase) (s : State) (a n : Nat) (hn : 0 < n)
    (h : E.valid s a n = true) : s.arenaCur ≠ 0 ∧ E.arenaBase ≤ a ∧ a + n ≤ s.arenaCur := by
  unfold Env.valid at h
  rw [hE] at h
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, bne_iff_ne, ne_eq] at h
  rcases h with h | h
  · omega
  · refine ⟨?_, ?_, ?_⟩ <;> omega

end Tl0.X86.Tac

/-- One rule of the judgments (Tl0.Logic) on the first goal, in any
environment: valid loads and stores in the arena, sums and products that do
not wrap (side conditions by omega over the operands' numbers). -/
syntax (name := x86EvStep) "x86_ev_step" : tactic
macro_rules
  | `(tactic| x86_ev_step) => `(tactic| first
    | dsimp only [List.zip_cons_cons, List.zip_nil_left, List.zip_nil_right, List.reverse_cons, List.reverse_nil,
        List.nil_append, List.cons_append]
    | exact Tl0.EvSs.nil
    | (apply Tl0.EvSs.ret; apply Tl0.EvS.ret)
    | apply Tl0.EvSs.cons
    | apply Tl0.EvS.decl
    | apply Tl0.EvS.expr
    | apply Tl0.EvS.assign
    | exact Tl0.EvE.num
    | (apply Tl0.EvE.var; rfl)
    | apply Tl0.EvE.bin (by decide) (by decide)
    | apply Tl0.EvE.intr
    | apply Tl0.EvE.call
    | exact Tl0.EvA.nil
    | apply Tl0.EvA.cons
    | apply Tl0.EvC.mk
    | (apply Tl0.binop_add; simp only [BitVec.toNat_ofNat, BitVec.toNat_mul, Nat.reducePow, Nat.reduceMod]; omega)
    | (apply Tl0.X86.Tac.binop_mul; simp only [BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod]; omega)
    | (apply Tl0.intr_load64; apply Tl0.X86.Tac.valid8 <;>
        ((try simp only [BitVec.toNat_add, BitVec.toNat_mul, BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod]);
         first | assumption | omega))
    | (apply Tl0.intr_store64; apply Tl0.X86.Tac.valid8 <;>
        ((try simp only [BitVec.toNat_add, BitVec.toNat_mul, BitVec.toNat_ofNat, Nat.reducePow, Nat.reduceMod]);
         first | assumption | omega))
    | (show _ = _; rfl)
    | (show _ ≤ _; first | omega | ((try dsimp only); omega))
    | fail "x86_ev: no rule applies")

/-- The rules applied left to right, depth first, until none applies. -/
syntax (name := x86Ev) "x86_ev" : tactic
macro_rules
  | `(tactic| x86_ev) => `(tactic| repeat x86_ev_step)


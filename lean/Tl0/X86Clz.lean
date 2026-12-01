/-
  tl0c's x86-64 code for exec/word.tl's leading-zero count refines its tl0
  semantics: Tl0.X86.Gen.w_nlz32.obligation (scripts/tl0tv.sh --lean),
  proved for the program of the parser's reading of w_nlz32.

  The code is a binary search: four blocks of cmp rsi, imm / jae / or rdi,
  bit / shl rsi, sh and a last cmp against 2^31 that sets the low bit. Each
  block is one lemma over any code that holds it at any address (blk_shl,
  blk_lo), and each instruction one lemma that names the next state by its
  rip, registers and memory (st_*), so a run is a chain of lemma
  applications: no machine state is ever written out, and there is no run
  per path (32 here). sv and sn are a block's effect on the value and on
  the count, in the source's terms.
-/
import Tl0.X86Bit
import Tl0.X86Gen.w_nlz32

namespace Tl0.X86.Clz
open Tl0 Tl0.X86 Tl0.X86.Bit

/-- The machine runs from s to a state where Q holds. -/
abbrev Reach (c : Code) (s : MState) (Q : MState → Prop) : Prop := ∃ n ms', exec c n s = some ms' ∧ Q ms'

/-- One instruction: fetched at rip, its next state described by P. -/
theorem go {c : Code} {s : MState} {i : Insn} {len : Nat} {Q : MState → Prop} (P : MState → Prop)
    (hf : fetch c s.rip = some (i, len)) (hs : ∃ s', step i (s.rip + len) s = some s' ∧ P s')
    (k : ∀ s', P s' → Reach c s' Q) : Reach c s Q := by
  obtain ⟨s', h1, h2⟩ := hs
  exact run_step hf h1 (k s' h2)

/-! ## Instructions, as facts about the next state -/

theorem st_cmpI (r : Reg) (imm : Word) (next : Nat) (s : MState) :
    ∃ s', step (.aluMI .cmp (.reg r) imm) next s = some s' ∧ s'.rip = next ∧ s'.regs = s.regs ∧
      s'.mem = s.mem ∧ s'.cf = decide ((s.regs r).toNat < imm.toNat) :=
  ⟨_, rfl, rfl, rfl, rfl, rfl⟩

theorem st_cmpR (r r2 : Reg) (next : Nat) (s : MState) :
    ∃ s', step (.aluMR .cmp (.reg r) r2) next s = some s' ∧ s'.rip = next ∧ s'.regs = s.regs ∧
      s'.mem = s.mem ∧ s'.cf = decide ((s.regs r).toNat < (s.regs r2).toNat) :=
  ⟨_, rfl, rfl, rfl, rfl, rfl⟩

theorem st_jcc (cc : Cond) (rel : Int) (next : Nat) (s : MState) :
    ∃ s', step (.jcc cc rel) next s = some s' ∧
      s'.rip = (if X86.cond s cc then jumpTo next rel else next) ∧ s'.regs = s.regs ∧ s'.mem = s.mem :=
  ⟨if X86.cond s cc then { s with rip := jumpTo next rel } else { s with rip := next }, rfl,
    by cases X86.cond s cc <;> rfl, by cases X86.cond s cc <;> rfl, by cases X86.cond s cc <;> rfl⟩

theorem st_jmp (rel : Int) (next : Nat) (s : MState) :
    ∃ s', step (.jmp rel) next s = some s' ∧ s'.rip = jumpTo next rel ∧ s'.regs = s.regs ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, rfl, rfl⟩

theorem st_orI (r : Reg) (imm : Word) (next : Nat) (s : MState) :
    ∃ s', step (.aluMI .or (.reg r) imm) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then s.regs r ||| imm else s.regs x) ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

theorem st_subI (r : Reg) (imm : Word) (next : Nat) (s : MState) :
    ∃ s', step (.aluMI .sub (.reg r) imm) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then s.regs r - imm else s.regs x) ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

theorem st_shiftI (op : ShiftOp) (r : Reg) (cnt : Nat) (next : Nat) (s : MState) (h : cnt % 64 ≠ 0) :
    ∃ s', step (.shiftI op (.reg r) cnt) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then shiftR op (s.regs r) (cnt % 64) else s.regs x) ∧ s'.mem = s.mem := by
  refine ⟨_, rfl, ?_, ?_, ?_⟩
  · simp only [shiftStep, h, ite_false]; rfl
  · intro x; simp only [shiftStep, h, ite_false]; rfl
  · simp only [shiftStep, h, ite_false]; rfl

theorem st_movImm (r : Reg) (imm : Word) (next : Nat) (s : MState) :
    ∃ s', step (.movImm r imm) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then imm else s.regs x) ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

theorem st_movRR (r r2 : Reg) (next : Nat) (s : MState) :
    ∃ s', step (.movMR (.reg r) r2) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then s.regs r2 else s.regs x) ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

theorem st_store (b : Reg) (d : Word) (r2 : Reg) (next : Nat) (s : MState) :
    ∃ s', step (.movMR (.mem b d) r2) next s = some s' ∧ s'.rip = next ∧ s'.regs = s.regs ∧
      s'.mem = s.mem.write64 (s.regs b + d).toNat (s.regs r2) :=
  ⟨_, rfl, rfl, rfl, rfl⟩

theorem st_load (r b : Reg) (d : Word) (next : Nat) (s : MState) :
    ∃ s', step (.movRM r (.mem b d)) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then s.mem.read64 (s.regs b + d).toNat else s.regs x) ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

theorem st_push (r : Reg) (next : Nat) (s : MState) :
    ∃ s', step (.push (.reg r)) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = rsp then s.regs rsp - 8 else s.regs x) ∧
      s'.mem = s.mem.write64 (s.regs rsp - 8).toNat (s.regs r) :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

theorem st_pop (r : Reg) (next : Nat) (s : MState) :
    ∃ s', step (.pop r) next s = some s' ∧ s'.rip = next ∧
      (∀ x, s'.regs x = if x = r then s.mem.read64 (s.regs rsp).toNat
        else if x = rsp then s.regs rsp + 8 else s.regs x) ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

theorem st_ret (next : Nat) (s : MState) :
    ∃ s', step .ret next s = some s' ∧ s'.rip = (s.mem.read64 (s.regs rsp).toNat).toNat ∧
      (∀ x, s'.regs x = if x = rsp then s.regs rsp + 8 else s.regs x) ∧ s'.mem = s.mem :=
  ⟨_, rfl, rfl, fun _ => rfl, rfl⟩

/-! ## The blocks -/

/-- A block's effect on the value: shifted left by sh when below m. -/
def sv (v : Word) (m sh : Nat) : Word := if v.toNat < m then v <<< sh else v

/-- A block's effect on the count: bit set when the value is below m. -/
def sn (v n : Word) (m : Nat) (bit : Word) : Word := if v.toNat < m then n ||| bit else n

/-- cmp rsi, imm; jae +11; or rdi, bit; shl rsi, sh. -/
theorem blk_shl {c : Code} {sh m : Nat} {imm bit : Word} {Q : MState → Prop} (s : MState)
    (hf1 : fetch c s.rip = some (.aluMI .cmp (.reg 6) imm, 7))
    (hf2 : fetch c (s.rip + 7) = some (.jcc .ae 11, 6))
    (hf3 : fetch c (s.rip + 13) = some (.aluMI .or (.reg 7) bit, 7))
    (hf4 : fetch c (s.rip + 20) = some (.shiftI .shl (.reg 6) sh, 4))
    (him : imm.toNat = m) (hsh : 0 < sh ∧ sh < 64)
    (k : ∀ s' : MState, s'.rip = s.rip + 24 →
      s'.regs 6 = sv (s.regs 6) m sh → s'.regs 7 = sn (s.regs 6) (s.regs 7) m bit →
      (∀ r, r ≠ 6 → r ≠ 7 → s'.regs r = s.regs r) → s'.mem = s.mem → Reach c s' Q) :
    Reach c s Q := by
  have hm : sh % 64 = sh := Nat.mod_eq_of_lt hsh.2
  have hz : sh % 64 ≠ 0 := by omega
  subst him
  refine go _ hf1 (st_cmpI 6 imm _ s) ?_
  rintro s1 ⟨r1, g1, m1, f1⟩
  refine go _ (by rw [r1]; exact hf2) (st_jcc .ae 11 _ s1) ?_
  rintro s2 ⟨r2, g2, m2⟩
  by_cases hlt : (s.regs 6).toNat < imm.toNat
  · have hc : X86.cond s1 .ae = false := by simp [X86.cond, f1, hlt]
    simp only [hc, Bool.false_eq_true, ite_false, r1] at r2
    have q2 : s2.rip = s.rip + 13 := by omega
    refine go _ (by rw [q2]; exact hf3) (st_orI 7 bit _ s2) ?_
    rintro s3 ⟨r3, g3, m3⟩
    have q3 : s3.rip = s.rip + 20 := by omega
    refine go _ (by rw [q3]; exact hf4) (st_shiftI .shl 6 sh _ s3 hz) ?_
    rintro s4 ⟨r4, g4, m4⟩
    refine k s4 (by omega) ?_ ?_ ?_ ?_
    · rw [g4]; simp [g3, g2, g1, sv, hlt, shiftR, hm]
    · rw [g4]; simp [g3, g2, g1, sn, hlt]
    · intro r h6 h7; rw [g4, if_neg h6, g3, if_neg h7, g2, g1]
    · rw [m4, m3, m2, m1]
  · have hc : X86.cond s1 .ae = true := by simp [X86.cond, f1, hlt]
    simp only [hc, ite_true, r1, jumpTo] at r2
    refine k s2 (by omega) ?_ ?_ ?_ ?_
    · simp [g2, g1, sv, hlt]
    · simp [g2, g1, sn, hlt]
    · intro r _ _; rw [g2, g1]
    · rw [m2, m1]

/-- mov ecx, imm; cmp rsi, rcx; jae +7; or rdi, bit. -/
theorem blk_lo {c : Code} {m : Nat} {imm bit : Word} {Q : MState → Prop} (s : MState)
    (hf1 : fetch c s.rip = some (.movImm 1 imm, 5))
    (hf2 : fetch c (s.rip + 5) = some (.aluMR .cmp (.reg 6) 1, 3))
    (hf3 : fetch c (s.rip + 8) = some (.jcc .ae 7, 6))
    (hf4 : fetch c (s.rip + 14) = some (.aluMI .or (.reg 7) bit, 7))
    (him : imm.toNat = m)
    (k : ∀ s' : MState, s'.rip = s.rip + 21 → s'.regs 7 = sn (s.regs 6) (s.regs 7) m bit →
      (∀ r, r ≠ 1 → r ≠ 7 → s'.regs r = s.regs r) → s'.mem = s.mem → Reach c s' Q) :
    Reach c s Q := by
  subst him
  refine go _ hf1 (st_movImm 1 imm _ s) ?_
  rintro s1 ⟨r1, g1, m1⟩
  refine go _ (by rw [r1]; exact hf2) (st_cmpR 6 1 _ s1) ?_
  rintro s2 ⟨r2, g2, m2, f2⟩
  have q2 : s2.rip = s.rip + 8 := by omega
  refine go _ (by rw [q2]; exact hf3) (st_jcc .ae 7 _ s2) ?_
  rintro s3 ⟨r3, g3, m3⟩
  have e6 : s1.regs 6 = s.regs 6 := by simp [g1]
  have e1 : s1.regs 1 = imm := by simp [g1]
  by_cases hlt : (s.regs 6).toNat < imm.toNat
  · have hc : X86.cond s2 .ae = false := by simp [X86.cond, f2, e6, e1, hlt]
    simp only [hc, Bool.false_eq_true, ite_false, q2] at r3
    refine go _ (by rw [r3]; exact hf4) (st_orI 7 bit _ s3) ?_
    rintro s4 ⟨r4, g4, m4⟩
    refine k s4 (by omega) ?_ ?_ ?_
    · rw [g4]; simp [g3, g2, g1, sn, hlt]
    · intro r h1 h7; rw [g4, if_neg h7, g3, g2, g1, if_neg h1]
    · rw [m4, m3, m2, m1]
  · have hc : X86.cond s2 .ae = true := by simp [X86.cond, f2, e6, e1, hlt]
    simp only [hc, ite_true, q2, jumpTo] at r3
    refine k s3 (by omega) ?_ ?_ ?_
    · rw [g3, g2]; simp [g1, sn, hlt]
    · intro r h1 _; rw [g3, g2, g1]; simp [h1]
    · rw [m3, m2, m1]

/-! ## w_nlz32 -/

/-! ## Evaluating past a branch on a symbolic value -/

theorem bind_ite {α β : Type} (c : Prop) [Decidable c] (a b : R α) (f : α → State → R β) :
    (if c then a else b).bind f = if c then a.bind f else b.bind f := by split <;> rfl

theorem leave_ite (s0 : State) (c : Prop) [Decidable c] (a b : R Flow) :
    R.leave s0 (if c then a else b) = if c then R.leave s0 a else R.leave s0 b := by split <;> rfl

theorem leave_ok (s0 : State) (fl : Flow) (s : State) :
    R.leave s0 (.ok fl s) = .ok fl.value { s with locals := s0.locals, depth := s0.depth } := rfl

theorem scope_ok (n : Nat) (fl : Flow) (s : State) :
    R.scope n (.ok fl s) = .ok fl { s with locals := s.locals.drop (s.locals.length - n) } := rfl

theorem lt_eq_false {a b : Nat} (h : b ≤ a) : (a < b) = False :=
  propext ⟨fun h' => absurd h (Nat.not_le.mpr h'), False.elim⟩

namespace Nlz32

def prog : Program :=
{ globals := [],
  fns := [{ name := "w_nlz32",
            params := ["x"],
            body := [Tl0.Stmt.decl "v" (Tl0.Expr.var "x"),
            Tl0.Stmt.decl "n" (Tl0.Expr.num 0x0000000000000000#64),
            Tl0.Stmt.ite
              (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000000010000#64))
              [Tl0.Stmt.assign "n"
                 (Tl0.Expr.bin (Tl0.BinOp.bor) (Tl0.Expr.var "n") (Tl0.Expr.num 0x0000000000000010#64)),
               Tl0.Stmt.assign "v"
                 (Tl0.Expr.bin (Tl0.BinOp.shl) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000000000010#64))]
              [],
            Tl0.Stmt.ite
              (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000001000000#64))
              [Tl0.Stmt.assign "n"
                 (Tl0.Expr.bin (Tl0.BinOp.bor) (Tl0.Expr.var "n") (Tl0.Expr.num 0x0000000000000008#64)),
               Tl0.Stmt.assign "v"
                 (Tl0.Expr.bin (Tl0.BinOp.shl) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000000000008#64))]
              [],
            Tl0.Stmt.ite
              (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000010000000#64))
              [Tl0.Stmt.assign "n"
                 (Tl0.Expr.bin (Tl0.BinOp.bor) (Tl0.Expr.var "n") (Tl0.Expr.num 0x0000000000000004#64)),
               Tl0.Stmt.assign "v"
                 (Tl0.Expr.bin (Tl0.BinOp.shl) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000000000004#64))]
              [],
            Tl0.Stmt.ite
              (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000040000000#64))
              [Tl0.Stmt.assign "n"
                 (Tl0.Expr.bin (Tl0.BinOp.bor) (Tl0.Expr.var "n") (Tl0.Expr.num 0x0000000000000002#64)),
               Tl0.Stmt.assign "v"
                 (Tl0.Expr.bin (Tl0.BinOp.shl) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000000000002#64))]
              [],
            Tl0.Stmt.ite
              (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "v") (Tl0.Expr.num 0x0000000080000000#64))
              [Tl0.Stmt.assign "n"
                 (Tl0.Expr.bin (Tl0.BinOp.bor) (Tl0.Expr.var "n") (Tl0.Expr.num 0x0000000000000001#64))]
              [],
            Tl0.Stmt.ret (some (Tl0.Expr.var "n"))] }] }

def E1 : Env := { fns := prog.fns, globals := [], dataEnd := dataBase }

/-- The source's value, block by block. -/
def nlz32 (x : Word) : Word :=
  let n1 := sn x 0x0000000000000000#64 65536 0x0000000000000010#64
  let v1 := sv x 65536 16
  let n2 := sn v1 n1 16777216 0x0000000000000008#64
  let v2 := sv v1 16777216 8
  let n3 := sn v2 n2 268435456 0x0000000000000004#64
  let v3 := sv v2 268435456 4
  let n4 := sn v3 n3 1073741824 0x0000000000000002#64
  let v4 := sv v3 1073741824 2
  sn v4 n4 2147483648 0x0000000000000001#64

set_option maxHeartbeats 8000000 in
theorem src (s : State) (x : Word) (hd : s.depth + 1 ≤ maxDepth) :
    callFn E1 60 "w_nlz32" [x] s = .ok (nlz32 x) s := by
  have hd' : ¬ s.depth + 1 > maxDepth := by omega
  simp [callFn, Env.fn?, execStmts, execStmt, evalExpr, lookupLocal, setLocal, binop, bool, scope_ok,
    leave_ok, Flow.value, E1, prog, hd', bind_ite, leave_ite]
  repeat' split
  all_goals (try simp only [Nat.not_le] at *); simp [nlz32, sv, sn, lt_eq_false, *]

/-! ## The machine -/

def code : Code := [(4207200, Tl0.X86.Insn.push (Tl0.X86.Operand.reg 5), 1),
 (4207201, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 5) 4, 3),
 (4207204, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.sub) (Tl0.X86.Operand.reg 4) 0x0000000000000020#64, 7),
 (4207211, Tl0.X86.Insn.movMR (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64) 0, 7),
 (4207218, Tl0.X86.Insn.movRM 0 (Tl0.X86.Operand.mem 5 0xffffffffffffffe8#64), 7),
 (4207225, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 6) 0, 3),
 (4207228, Tl0.X86.Insn.movImm 7 0x0000000000000000#64, 5),
 (4207233, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 0x0000000000010000#64, 7),
 (4207240, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) 11, 6),
 (4207246, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.or) (Tl0.X86.Operand.reg 7) 0x0000000000000010#64, 7),
 (4207253, Tl0.X86.Insn.shiftI (Tl0.X86.ShiftOp.shl) (Tl0.X86.Operand.reg 6) 16, 4),
 (4207257, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 0x0000000001000000#64, 7),
 (4207264, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) 11, 6),
 (4207270, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.or) (Tl0.X86.Operand.reg 7) 0x0000000000000008#64, 7),
 (4207277, Tl0.X86.Insn.shiftI (Tl0.X86.ShiftOp.shl) (Tl0.X86.Operand.reg 6) 8, 4),
 (4207281, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 0x0000000010000000#64, 7),
 (4207288, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) 11, 6),
 (4207294, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.or) (Tl0.X86.Operand.reg 7) 0x0000000000000004#64, 7),
 (4207301, Tl0.X86.Insn.shiftI (Tl0.X86.ShiftOp.shl) (Tl0.X86.Operand.reg 6) 4, 4),
 (4207305, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 0x0000000040000000#64, 7),
 (4207312, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) 11, 6),
 (4207318, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.or) (Tl0.X86.Operand.reg 7) 0x0000000000000002#64, 7),
 (4207325, Tl0.X86.Insn.shiftI (Tl0.X86.ShiftOp.shl) (Tl0.X86.Operand.reg 6) 2, 4),
 (4207329, Tl0.X86.Insn.movImm 1 0x0000000080000000#64, 5),
 (4207334, Tl0.X86.Insn.aluMR (Tl0.X86.AluOp.cmp) (Tl0.X86.Operand.reg 6) 1, 3),
 (4207337, Tl0.X86.Insn.jcc (Tl0.X86.Cond.ae) 7, 6),
 (4207343, Tl0.X86.Insn.aluMI (Tl0.X86.AluOp.or) (Tl0.X86.Operand.reg 7) 0x0000000000000001#64, 7),
 (4207350, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 0) 7, 3),
 (4207353, Tl0.X86.Insn.jmp 5, 5),
 (4207358, Tl0.X86.Insn.movImm 0 0x0000000000000000#64, 5),
 (4207363, Tl0.X86.Insn.movMR (Tl0.X86.Operand.reg 4) 5, 3),
 (4207366, Tl0.X86.Insn.pop 5, 1),
 (4207367, Tl0.X86.Insn.ret, 1)]

set_option maxRecDepth 100000 in
theorem decode_eq : decodeAll [Gen.w_nlz32.seg] = some code := by decide

set_option maxHeartbeats 8000000 in
theorem run (ms : MState) (sp ra : Nat) (x : Word)
    (hrip : ms.rip = 4207200) (hsp : ms.regs rsp = BitVec.ofNat 64 sp)
    (hsp1 : 40 ≤ sp) (hsp2 : sp + 16 < 2 ^ 64) (hra2 : ra < 2 ^ 64)
    (hra : ms.mem.read64 sp = BitVec.ofNat 64 ra) (hx : ms.regs rax = x) :
    Reach code ms (fun ms' => ms'.rip = ra ∧ ms'.regs rax = nlz32 x ∧
      ms'.regs rsp = ms.regs rsp + 8 ∧
      (∀ r, r ≠ rax → r ≠ rcx → r ≠ rsi → r ≠ rdi → r ≠ rsp → ms'.regs r = ms.regs r) ∧
      ∀ y, ¬ (sp - 40 ≤ y ∧ y < sp) → ms'.mem y = ms.mem y) := by
  have hA : (ms.regs rsp - 8).toNat = sp - 8 := by rw [hsp]; bv_omega
  have hB : (ms.regs rsp - 8 + 0xffffffffffffffe8#64).toNat = sp - 32 := by rw [hsp]; bv_omega
  have hspN : (ms.regs rsp).toNat = sp := by rw [hsp]; bv_omega
  -- the prologue
  refine go _ (by rw [hrip]; rfl) (st_push 5 _ ms) ?_
  rintro s1 ⟨r1, g1, m1⟩
  refine go _ (by rw [show s1.rip = 4207201 by omega]; rfl) (st_movRR 5 4 _ s1) ?_
  rintro s2 ⟨r2, g2, m2⟩
  refine go _ (by rw [show s2.rip = 4207204 by omega]; rfl) (st_subI 4 _ _ s2) ?_
  rintro s3 ⟨r3, g3, m3⟩
  refine go _ (by rw [show s3.rip = 4207211 by omega]; rfl) (st_store 5 _ 0 _ s3) ?_
  rintro s4 ⟨r4, g4, m4⟩
  refine go _ (by rw [show s4.rip = 4207218 by omega]; rfl) (st_load 0 5 _ _ s4) ?_
  rintro s5 ⟨r5, g5, m5⟩
  refine go _ (by rw [show s5.rip = 4207225 by omega]; rfl) (st_movRR 6 0 _ s5) ?_
  rintro s6 ⟨r6, g6, m6⟩
  refine go _ (by rw [show s6.rip = 4207228 by omega]; rfl) (st_movImm 7 _ _ s6) ?_
  rintro s7 ⟨r7, g7, m7⟩
  have q7 : s7.rip = 4207233 := by omega
  have k5 : s3.regs 5 = ms.regs rsp - 8 := by simp [g3, g2, g1]
  have k0 : s3.regs 0 = x := by
    rw [g3, if_neg (by decide), g2, if_neg (by decide), g1, if_neg (by decide)]; exact hx
  have m4' : s4.mem = (ms.mem.write64 (sp - 8) (ms.regs rbp)).write64 (sp - 32) x := by
    rw [m4, m3, m2, m1, hA, k5, hB, k0]
  have k6 : s7.regs 6 = x := by
    rw [g7, if_neg (by decide), g6, if_pos rfl, g5, if_pos rfl, m4', g4, k5, hB]
    exact Mem.read64_write64_same _ _ _
  have k7 : s7.regs 7 = 0x0000000000000000#64 := by simp [g7]
  -- the blocks
  refine blk_shl (c := code) s7 (by rw [q7]; rfl) (by rw [q7]; rfl) (by rw [q7]; rfl) (by rw [q7]; rfl)
    (m := 65536) rfl (by decide) ?_
  intro t1 p1 v1 n1 o1 mm1
  refine blk_shl (c := code) t1 (by rw [p1, q7]; rfl) (by rw [p1, q7]; rfl) (by rw [p1, q7]; rfl)
    (by rw [p1, q7]; rfl) (m := 16777216) rfl (by decide) ?_
  intro t2 p2 v2 n2 o2 mm2
  refine blk_shl (c := code) t2 (by rw [p2, p1, q7]; rfl) (by rw [p2, p1, q7]; rfl) (by rw [p2, p1, q7]; rfl)
    (by rw [p2, p1, q7]; rfl) (m := 268435456) rfl (by decide) ?_
  intro t3 p3 v3 n3 o3 mm3
  refine blk_shl (c := code) t3 (by rw [p3, p2, p1, q7]; rfl) (by rw [p3, p2, p1, q7]; rfl)
    (by rw [p3, p2, p1, q7]; rfl) (by rw [p3, p2, p1, q7]; rfl) (m := 1073741824) rfl (by decide) ?_
  intro t4 p4 v4 n4 o4 mm4
  refine blk_lo (c := code) t4 (by rw [p4, p3, p2, p1, q7]; rfl) (by rw [p4, p3, p2, p1, q7]; rfl)
    (by rw [p4, p3, p2, p1, q7]; rfl) (by rw [p4, p3, p2, p1, q7]; rfl) (m := 2147483648) rfl ?_
  intro t5 p5 n5 o5 mm5
  have hval : t5.regs 7 = nlz32 x := by
    rw [n5, v4, n4, v3, n3, v2, n2, v1, n1, k6, k7]; rfl
  -- the others: t5's registers but rcx, rsi and rdi are s7's
  have o : ∀ r, r ≠ 1 → r ≠ 6 → r ≠ 7 → t5.regs r = s7.regs r := by
    intro r h1 h6 h7; rw [o5 r h1 h7, o4 r h6 h7, o3 r h6 h7, o2 r h6 h7, o1 r h6 h7]
  have tm : t5.mem = s4.mem := by rw [mm5, mm4, mm3, mm2, mm1, m7, m6, m5]
  have q5 : t5.rip = 4207350 := by omega
  -- the epilogue
  refine go _ (by rw [q5]; rfl) (st_movRR 0 7 _ t5) ?_
  rintro e1 ⟨u1, f1, l1⟩
  refine go _ (by rw [show e1.rip = 4207353 by omega]; rfl) (st_jmp _ _ e1) ?_
  rintro e2 ⟨u2, f2, l2⟩
  refine go _ (by rw [u2, u1, q5]; rfl) (st_movRR 4 5 _ e2) ?_
  rintro e3 ⟨u3, f3, l3⟩
  refine go _ (by rw [u3, u2, u1, q5]; rfl) (st_pop 5 _ e3) ?_
  rintro e4 ⟨u4, f4, l4⟩
  refine go _ (by rw [u4, u3, u2, u1, q5]; rfl) (st_ret _ e4) ?_
  rintro e5 ⟨u5, f5, l5⟩
  have b5 : t5.regs 5 = ms.regs rsp - 8 := by
    rw [o 5 (by decide) (by decide) (by decide)]; simp [g7, g6, g5, g4, k5]
  have e3sp : e3.regs rsp = ms.regs rsp - 8 := by simp [f3, f2, f1, b5]
  have e3m : e3.mem = (ms.mem.write64 (sp - 8) (ms.regs rbp)).write64 (sp - 32) x := by
    rw [l3, l2, l1, tm, m4']
  have hpop : e3.mem.read64 (e3.regs rsp).toNat = ms.regs rbp := by
    rw [e3m, e3sp, hA, rd_far _ _ _ _ (by omega), rd_eq _ _ _ _ rfl]
  have e4sp : e4.regs rsp = ms.regs rsp := by
    rw [f4, if_neg (by decide), if_pos rfl, e3sp, BitVec.sub_add_cancel]
  apply run_done
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  · rw [u5, e4sp, hspN, l4, e3m, rd_far _ _ _ _ (by omega), rd_far _ _ _ _ (by omega), hra,
      BitVec.toNat_ofNat, Nat.mod_eq_of_lt hra2]
  · rw [f5, if_neg (by decide), f4, if_neg (by decide), if_neg (by decide), f3, if_neg (by decide), f2, f1,
      if_pos rfl, hval]
  · simp [f5, e4sp]
  · intro r h0 h1 h6 h7 h4
    simp only [rax, rcx, rsi, rdi, rsp] at h0 h1 h6 h7 h4
    rw [f5, if_neg h4, f4]
    by_cases h5 : r = 5
    · subst h5; simp [hpop]
    · rw [if_neg h5, if_neg h4, f3, if_neg h4, f2, f1, if_neg h0, o r h1 h6 h7, g7, if_neg h7, g6, if_neg h6,
        g5, if_neg h0, g4, g3, if_neg h4, g2, if_neg h5, g1, if_neg h4]
  · intro y hy
    rw [l5, l4, e3m, w_far _ _ _ _ (by omega), w_far _ _ _ _ (by omega)]

set_option maxHeartbeats 4000000 in
/-- tl0c's code for w_nlz32 refines its semantics (the generated obligation). -/
theorem refines : Gen.w_nlz32.obligation E1 := by
  refine ⟨code, decode_eq, ?_⟩
  intro s vs hpre hdep
  obtain ⟨hlen, _⟩ := hpre
  match vs, hlen with
  | [x], _ =>
  have hsrc := src s x (by omega)
  refine ⟨⟨_, _, 60, hsrc⟩, ?_⟩
  intro v s'' hev' ms ra hstart hent hmem hra2 _ hst
  obtain ⟨rfl, rfl⟩ := EvC.det ⟨60, hsrc⟩ hev'
  obtain ⟨hret, _, hargs⟩ := hent
  obtain ⟨sp, hspN⟩ : ∃ sp, (ms.regs rsp).toNat = sp := ⟨_, rfl⟩
  obtain ⟨hK, hhi, _⟩ := hst
  simp only [hspN, List.length_cons, List.length_nil] at hK hhi hret ⊢
  have hsp : ms.regs rsp = BitVec.ofNat 64 sp := by
    apply BitVec.eq_of_toNat_eq; rw [BitVec.toNat_ofNat, hspN]; omega
  have hx : ms.regs rax = x := by
    have h0 := hargs
    simp only [Args, List.length_cons, List.length_nil] at h0
    rw [if_pos (by omega)] at h0
    simpa [argReg] using h0 0 (by simp)
  have hrip : ms.rip = 4207200 := by
    simp only [List.head?_cons, Option.map_some, Option.some.injEq, Gen.w_nlz32.seg] at hstart
    exact hstart.symm
  obtain ⟨n, ms', hex, hrip', hrax, hrsp, hregs, hmem'⟩ :=
    run ms sp ra x hrip hsp (by omega) (by omega) hra2 hret hx
  refine ⟨n, ms', hex, hrip', hrax, hrsp, ?_, ?_⟩
  · intro r hs h4
    exact hregs r (fun h => hs (by simp [scratch, h])) (fun h => hs (by simp [scratch, h]))
      (fun h => hs (by simp [scratch, h])) (fun h => hs (by simp [scratch, h])) h4
  · intro y hy
    rw [hspN] at hy
    rw [hmem' y hy, hmem]

/-! The obligation's environment holds the generated file's source text, as the parser reads it. -/
#guard (match Parse.program Gen.w_nlz32.source with
  | .ok p => p.fns == prog.fns
  | .error _ => false)

end Nlz32

end Tl0.X86.Clz

/-
  A symbolic executor for the x86-64 model (Tl0/X86.lean), proved sound,
  for tl0c's straight-line code: absRun runs the decoded code over an
  abstract state (Abs) that knows some registers (as values, or as S + c
  for the entry rsp S), the 8-byte slots of the frame below S (by their
  offset from S), the memory outside the frame (dmem) and the flags, and
  collects what it could not decide itself (a load or store outside the
  frame, a conditional jump not taken) as propositions. absRun_sound: when
  those hold, exec reaches a state that the result describes.
-/
import Tl0.X86

namespace Tl0.X86.Sym
open Tl0 Tl0.X86

/-! ## Memory -/

theorem read64_congr {m m' : Mem} {a : Nat} (h : ∀ i, i < 8 → m (a + i) = m' (a + i)) :
    m.read64 a = m'.read64 a := by
  have h0 := h 0 (by omega)
  simp only [Nat.add_zero] at h0
  simp only [Mem.read64]
  rw [h0, h 1 (by omega), h 2 (by omega), h 3 (by omega), h 4 (by omega), h 5 (by omega), h 6 (by omega),
    h 7 (by omega)]

/-- A write leaves the bytes outside its 8. -/
theorem w_far (m : Mem) (a x : Nat) (v : Word) (h : x < a ∨ a + 8 ≤ x) : (m.write64 a v) x = m x := by
  simp only [Mem.write64, Mem.set]
  repeat (rw [ite_cond_eq_false _ _ (eq_false (by omega))])

/-- A write at the same address keeps two memories that agree at x agreeing. -/
theorem w_congr (m m' : Mem) (a x : Nat) (v : Word) (h : m x = m' x) :
    (m.write64 a v) x = (m'.write64 a v) x := by
  simp only [Mem.write64, Mem.set]
  split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;>
    split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> split <;> (try rfl) <;> exact h

/-! ## Values and the abstract state -/

/-- A register's value: S + c (c a constant, S the entry rsp) or a value. -/
inductive Val where
  | fp (c : Int)
  | v (w : Word)

def Val.eval (S : Word) : Val → Word
  | .fp c => S + BitVec.ofInt 64 c
  | .v w => w

structure Abs where
  rip : Nat
  regs : Reg → Option Val
  /-- The 8 bytes at S + e, for offsets e in the frame. -/
  slots : Int → Option Word
  /-- The memory outside the frame. -/
  dmem : Mem
  cf : Bool
  zf : Bool
  sf : Bool
  of : Bool

/-- The byte address S + e. -/
def addr (S : Word) (e : Int) : Nat := (S + BitVec.ofInt 64 e).toNat

/-- A slot of the frame: W bytes below S. -/
def inWin (W : Nat) (e : Int) : Bool := decide (-(W : Int) ≤ e ∧ e + 8 ≤ 0)

/-- 8 bytes in the U read-only bytes from S up (the return address and stack arguments). -/
def inUp (U : Nat) (e : Int) : Bool := decide (0 ≤ e ∧ e + 8 ≤ (U : Int))

/-- 8 bytes at x outside the frame [S - W, S). -/
def Out (S : Word) (W : Nat) (x : Nat) : Prop := x + 8 ≤ S.toNat - W ∨ S.toNat ≤ x

/-- The frame lies in the address space. -/
def FrameOk (S : Word) (W U : Nat) : Prop := W ≤ S.toNat ∧ S.toNat + U < 2 ^ 64

structure Holds (S : Word) (W : Nat) (A : Abs) (s : MState) : Prop where
  rip : s.rip = A.rip
  regs : ∀ r v, A.regs r = some v → s.regs r = v.eval S
  slots : ∀ e w, A.slots e = some w → inWin W e = true ∧ s.mem.read64 (addr S e) = w
  dmem : ∀ x, x < S.toNat - W ∨ S.toNat ≤ x → s.mem x = A.dmem x
  cf : s.cf = A.cf
  zf : s.zf = A.zf
  sf : s.sf = A.sf
  of : s.of = A.of

/-- All of a list of propositions. -/
def AllP : List Prop → Prop
  | [] => True
  | p :: ps => p ∧ AllP ps

theorem AllP.append {ps qs : List Prop} : AllP (ps ++ qs) ↔ AllP ps ∧ AllP qs := by
  induction ps with
  | nil => simp [AllP]
  | cons p ps ih => simp only [List.cons_append, AllP, ih, and_assoc]

/-! ## Address arithmetic -/

theorem ofInt_add (a b : Int) : BitVec.ofInt 64 (a + b) = BitVec.ofInt 64 a + BitVec.ofInt 64 b := by
  apply BitVec.eq_of_toNat_eq
  simp only [BitVec.toNat_ofInt, BitVec.toNat_add]
  omega

theorem ofInt_toInt (d : Word) : BitVec.ofInt 64 d.toInt = d := BitVec.ofInt_toInt

theorem fp_add (S : Word) (c : Int) (d : Word) :
    S + BitVec.ofInt 64 c + d = S + BitVec.ofInt 64 (c + d.toInt) := by
  rw [ofInt_add, ofInt_toInt, BitVec.add_assoc]

theorem fp_sub (S : Word) (c : Int) (d : Word) :
    S + BitVec.ofInt 64 c - d = S + BitVec.ofInt 64 (c - d.toInt) := by
  rw [Int.sub_eq_add_neg, ofInt_add, BitVec.sub_eq_add_neg, BitVec.add_assoc]
  congr 2
  apply BitVec.eq_of_toNat_eq
  simp only [BitVec.toNat_ofInt, BitVec.toNat_neg, BitVec.toInt]
  have := d.isLt
  split <;> omega

theorem addr_val {S : Word} {W U : Nat} (hF : FrameOk S W U) {e : Int} (h : -(W : Int) ≤ e ∧ e ≤ (U : Int)) :
    (addr S e : Int) = S.toNat + e := by
  unfold addr; unfold FrameOk at hF
  simp only [BitVec.toNat_add, BitVec.toNat_ofInt]
  have := S.isLt
  omega

theorem addr_win {S : Word} {W U : Nat} (hF : FrameOk S W U) {e : Int} (h : inWin W e = true) :
    S.toNat - W ≤ addr S e ∧ addr S e + 8 ≤ S.toNat := by
  simp only [inWin, decide_eq_true_eq] at h
  have := addr_val hF (e := e) ⟨h.1, by omega⟩
  unfold FrameOk at hF
  omega

theorem addr_up {S : Word} {W U : Nat} (hF : FrameOk S W U) {e : Int} (h : inUp U e = true) :
    S.toNat ≤ addr S e := by
  simp only [inUp, decide_eq_true_eq] at h
  have := addr_val hF (e := e) ⟨by omega, by omega⟩
  omega

/-! ## Reading and writing operands -/

def upd (f : Reg → Option Val) (r : Reg) (v : Val) : Reg → Option Val := fun x => if x = r then some v else f x

def slotSet (sl : Int → Option Word) (e : Int) (w : Word) : Int → Option Word :=
  fun e' => if e' = e then some w else if e' + 8 ≤ e ∨ e + 8 ≤ e' then sl e' else none

/-- The 8 bytes at frame offset e: a slot, or the read-only part above S. -/
def rdFp (S : Word) (W U : Nat) (A : Abs) (e : Int) : Option Word :=
  if inWin W e then A.slots e else if inUp U e then some (A.dmem.read64 (addr S e)) else none

def rdV (S : Word) (W U : Nat) (A : Abs) : Operand → Option (Val × List Prop)
  | .reg r => (A.regs r).map fun v => (v, [])
  | .mem b d =>
    match A.regs b with
    | some (.fp c) => (rdFp S W U A (c + d.toInt)).map fun w => (.v w, [])
    | some (.v a) => some (.v (A.dmem.read64 (a + d).toNat), [Out S W (a + d).toNat])
    | none => none
  | .memx .. => none

def wrV (S : Word) (W : Nat) (A : Abs) (o : Operand) (x : Val) : Option (Abs × List Prop) :=
  match o with
  | .reg r => some ({ A with regs := upd A.regs r x }, [])
  | .mem b d =>
    match A.regs b with
    | some (.fp c) =>
      if inWin W (c + d.toInt) then some ({ A with slots := slotSet A.slots (c + d.toInt) (x.eval S) }, [])
      else none
    | some (.v a) => some ({ A with dmem := A.dmem.write64 (a + d).toNat (x.eval S) }, [Out S W (a + d).toNat])
    | none => none
  | .memx .. => none

/-- s with A's flags. -/
def withFlags (s : MState) (A : Abs) : MState := { s with cf := A.cf, zf := A.zf, sf := A.sf, of := A.of }

/-- A state with A's flags, for cond and alu. -/
def flagState (A : Abs) : MState :=
  { regs := fun _ => 0, mem := Mem.zero, cf := A.cf, zf := A.zf, sf := A.sf, of := A.of, rip := 0 }

def condA (A : Abs) (c : Cond) : Bool := X86.cond (flagState A) c

/-- alu's result and flags. -/
def aluA (op : AluOp) (a b : Word) (A : Abs) : Option Word × Abs :=
  let p := alu op a b (flagState A)
  (p.1, { A with cf := p.2.cf, zf := p.2.zf, sf := p.2.sf, of := p.2.of })

/-- The value an ALU result gets: S + c stays S + c under add and sub of a constant. -/
def aluVal (op : AluOp) (x : Val) (imm : Word) (v : Word) : Val :=
  match op, x with
  | .add, .fp c => .fp (c + imm.toInt)
  | .sub, .fp c => .fp (c - imm.toInt)
  | _, _ => .v v

/-- One instruction, the next one at next; none when the executor cannot run it. -/
def absStep (S : Word) (W U : Nat) (i : Insn) (next : Nat) (A0 : Abs) : Option (Abs × List Prop) :=
  let A := { A0 with rip := next }
  match i with
  | .aluMR op rm r =>
    (rdV S W U A rm).bind fun xp => (A.regs r).bind fun y =>
      match aluA op (xp.1.eval S) (y.eval S) A with
      | (some v, A1) => (wrV S W A1 rm (.v v)).map fun ap => (ap.1, xp.2 ++ ap.2)
      | (none, A1) => some (A1, xp.2)
  | .aluRM op r rm =>
    (A.regs r).bind fun x => (rdV S W U A rm).bind fun yp =>
      match aluA op (x.eval S) (yp.1.eval S) A with
      | (some v, A1) => some ({ A1 with regs := upd A1.regs r (.v v) }, yp.2)
      | (none, A1) => some (A1, yp.2)
  | .aluMI op rm imm =>
    (rdV S W U A rm).bind fun xp =>
      match aluA op (xp.1.eval S) imm A with
      | (some v, A1) => (wrV S W A1 rm (aluVal op xp.1 imm v)).map fun ap => (ap.1, xp.2 ++ ap.2)
      | (none, A1) => some (A1, xp.2)
  | .movMR rm r => (A.regs r).bind fun x => wrV S W A rm x
  | .movRM r rm => (rdV S W U A rm).map fun xp => ({ A with regs := upd A.regs r xp.1 }, xp.2)
  | .movImm r imm => some ({ A with regs := upd A.regs r (.v imm) }, [])
  | .push rm =>
    (rdV S W U A rm).bind fun xp =>
      match A.regs rsp with
      | some (.fp c) =>
        (wrV S W { A with regs := upd A.regs rsp (.fp (c - 8)) } (.mem rsp 0) xp.1).map fun ap => (ap.1, xp.2 ++ ap.2)
      | _ => none
  | .pop r =>
    (rdV S W U A (.mem rsp 0)).bind fun xp =>
      match A.regs rsp with
      | some (.fp c) => some ({ A with regs := upd (upd A.regs rsp (.fp (c + 8))) r xp.1 }, xp.2)
      | _ => none
  | .setcc c r =>
    (A.regs r).map fun x => ({ A with regs := upd A.regs r (.v ((x.eval S &&& ~~~(0xff : Word)) ||| bool (condA A c))) }, [])
  | .movzx8 r src => (A.regs src).map fun x => ({ A with regs := upd A.regs r (.v (x.eval S &&& 0xff)) }, [])
  | .jcc c _ => some (A, [condA A c = false])
  | .jmp rel => some ({ A with rip := jumpTo next rel }, [])
  | .ret =>
    (rdV S W U A (.mem rsp 0)).bind fun xp =>
      match A.regs rsp with
      | some (.fp c) => some ({ A with regs := upd A.regs rsp (.fp (c + 8)), rip := (xp.1.eval S).toNat }, xp.2)
      | _ => none
  | .inc _ => none
  | .dec _ => none
  | .call _ => none
  | .ud2 => none
  | .bswap _ => none
  | .shiftI .. => none
  | .shiftCL .. => none

/-- Whether the executor stops before an instruction (a call: the caller's proof runs the callee's). -/
def stops : Insn → Bool
  | .call _ => true
  | _ => false

/-- n instructions from A.rip, stopping where rip leaves the code or at a call. -/
def absRun (S : Word) (W U : Nat) (c : Code) : Nat → Abs → Option (Abs × List Prop)
  | 0, A => some (A, [])
  | n + 1, A =>
    match fetch c A.rip with
    | none => some (A, [])
    | some (i, len) =>
      if stops i then some (A, [])
      else
        match absStep S W U i (A.rip + len) A with
        | none => none
        | some (A', ps) => (absRun S W U c n A').map fun aq => (aq.1, ps ++ aq.2)

/-! ## Soundness -/

section
variable {S : Word} {W U : Nat}

theorem Holds.withRip {A : Abs} {s : MState} (h : Holds S W A s) (n : Nat) :
    Holds S W { A with rip := n } { s with rip := n } :=
  ⟨rfl, h.regs, h.slots, h.dmem, h.cf, h.zf, h.sf, h.of⟩

theorem Holds.set {A : Abs} {s : MState} (h : Holds S W A s) (r : Reg) (x : Val) :
    Holds S W { A with regs := upd A.regs r x } (s.set r (x.eval S)) := by
  refine ⟨h.rip, ?_, h.slots, h.dmem, h.cf, h.zf, h.sf, h.of⟩
  intro r' v hv
  simp only [upd] at hv
  simp only [MState.set]
  split
  · rename_i he; simp only [he, ite_true, Option.some.injEq] at hv; rw [hv]
  · rename_i he; simp only [he, ite_false] at hv; exact h.regs r' v hv

theorem cond_eq {A : Abs} {s : MState} (h : Holds S W A s) (c : Cond) : X86.cond s c = condA A c := by
  cases c <;> simp [X86.cond, condA, flagState, h.cf, h.zf, h.sf, h.of]

theorem alu_eq (op : AluOp) (a b : Word) (s : MState) (A : Abs) :
    alu op a b s = ((aluA op a b A).1, withFlags s (aluA op a b A).2) := by
  cases op <;> rfl

theorem Holds.alu {A : Abs} {s : MState} (h : Holds S W A s) (op : AluOp) (a b : Word) :
    Holds S W (aluA op a b A).2 (withFlags s (aluA op a b A).2) :=
  ⟨h.rip, h.regs, h.slots, h.dmem, rfl, rfl, rfl, rfl⟩

theorem rdFp_sound (hF : FrameOk S W U) {A : Abs} {s : MState} (h : Holds S W A s) {e : Int} {w : Word}
    (hr : rdFp S W U A e = some w) : s.mem.read64 (addr S e) = w := by
  unfold rdFp at hr
  split at hr
  · exact (h.slots e w hr).2
  · split at hr
    · rename_i _ hu
      simp only [Option.some.injEq] at hr
      rw [← hr]
      apply read64_congr
      intro i _
      exact h.dmem _ (Or.inr (by have := addr_up hF hu; omega))
    · exact absurd hr (by simp)

theorem rdV_sound (hF : FrameOk S W U) {A : Abs} {s : MState} (h : Holds S W A s) {o : Operand} {x : Val}
    {p : List Prop} (hr : rdV S W U A o = some (x, p)) (hp : AllP p) : readOp s o = x.eval S := by
  cases o with
  | reg r =>
    simp only [rdV, Option.map_eq_some_iff, Prod.mk.injEq] at hr
    obtain ⟨v, hv, rfl, rfl⟩ := hr
    exact h.regs r v hv
  | mem b d =>
    simp only [rdV] at hr
    split at hr
    · rename_i c hb
      simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hr
      obtain ⟨w, hw, rfl, rfl⟩ := hr
      simp only [readOp, ea, h.regs b _ hb, Val.eval, fp_add]
      exact rdFp_sound hF h hw
    · rename_i a hb
      simp only [Option.some.injEq, Prod.mk.injEq] at hr
      obtain ⟨rfl, rfl⟩ := hr
      simp only [AllP, Out, and_true] at hp
      simp only [readOp, ea, h.regs b _ hb, Val.eval]
      apply read64_congr
      intro i _
      exact h.dmem _ (by omega)
    · exact absurd hr (by simp)
  | memx b x sh d => simp [rdV] at hr

theorem wrV_sound (hF : FrameOk S W U) {A A' : Abs} {s : MState} (h : Holds S W A s) {o : Operand} {x : Val}
    {p : List Prop} (hw : wrV S W A o x = some (A', p)) (hp : AllP p) :
    Holds S W A' (writeOp s o (x.eval S)) := by
  cases o with
  | reg r =>
    simp only [wrV, Option.some.injEq, Prod.mk.injEq] at hw
    obtain ⟨rfl, rfl⟩ := hw
    exact h.set r x
  | mem b d =>
    simp only [wrV] at hw
    split at hw
    · rename_i c hb
      split at hw
      · rename_i hin
        simp only [Option.some.injEq, Prod.mk.injEq] at hw
        obtain ⟨rfl, rfl⟩ := hw
        have he : ea s b d = addr S (c + d.toInt) := by simp only [ea, h.regs b _ hb, Val.eval, fp_add, addr]
        have hwin := addr_win hF hin
        refine ⟨h.rip, h.regs, ?_, ?_, h.cf, h.zf, h.sf, h.of⟩
        · intro e' w' hs
          simp only [slotSet] at hs
          simp only [writeOp, he]
          split at hs
          · rename_i hee
            simp only [Option.some.injEq] at hs
            subst hee; subst hs
            exact ⟨hin, Mem.read64_write64_same _ _ _⟩
          · split at hs
            · rename_i _ hfar
              obtain ⟨hin', hr'⟩ := h.slots e' w' hs
              refine ⟨hin', ?_⟩
              rw [Mem.read64_write64_far _ _ _ _ ?_, hr']
              simp only [inWin, decide_eq_true_eq] at hin hin'
              have := addr_val hF (e := c + d.toInt) ⟨hin.1, by omega⟩
              have := addr_val hF (e := e') ⟨hin'.1, by omega⟩
              omega
            · exact absurd hs (by simp)
        · intro y hy
          simp only [writeOp, he]
          rw [w_far _ _ _ _ (by omega)]
          exact h.dmem y hy
      · exact absurd hw (by simp)
    · rename_i a hb
      simp only [Option.some.injEq, Prod.mk.injEq] at hw
      obtain ⟨rfl, rfl⟩ := hw
      simp only [AllP, Out, and_true] at hp
      have he : ea s b d = (a + d).toNat := by simp only [ea, h.regs b _ hb, Val.eval]
      refine ⟨h.rip, h.regs, ?_, ?_, h.cf, h.zf, h.sf, h.of⟩
      · intro e' w' hs
        obtain ⟨hin', hr'⟩ := h.slots e' w' hs
        refine ⟨hin', ?_⟩
        simp only [writeOp, he]
        rw [Mem.read64_write64_far _ _ _ _ ?_, hr']
        have := addr_win hF hin'
        omega
      · intro y hy
        simp only [writeOp, he]
        exact w_congr _ _ _ _ _ (h.dmem y hy)
    · exact absurd hw (by simp)
  | memx b x sh d => simp [wrV] at hw

theorem Holds.alu' {A A1 : Abs} {s : MState} (h : Holds S W A s) {op : AluOp} {a b : Word} {r : Option Word}
    (he : aluA op a b A = (r, A1)) : Holds S W A1 (withFlags s A1) := by
  have := h.alu op a b
  rw [he] at this
  exact this

theorem aluVal_eval {op : AluOp} {x : Val} {imm v : Word} {A A1 : Abs} (he : aluA op (x.eval S) imm A = (some v, A1)) :
    (aluVal op x imm v).eval S = v := by
  have h1 := congrArg Prod.fst he
  cases op <;> cases x <;> simp only [aluA, alu, Option.some.injEq] at h1 <;>
    simp only [aluVal, Val.eval, ← h1, fp_add, fp_sub]

theorem push_eq (s : MState) (v : Word) : push64 s v = writeOp (s.set rsp (s.regs rsp - 8)) (.mem rsp 0) v := by
  simp [push64, writeOp, ea, MState.set]

theorem fp_add8 (S : Word) (c : Int) : S + BitVec.ofInt 64 c + 8 = S + BitVec.ofInt 64 (c + 8) := by
  rw [fp_add]; rfl

theorem fp_sub8 (S : Word) (c : Int) : S + BitVec.ofInt 64 c - 8 = S + BitVec.ofInt 64 (c - 8) := by
  rw [fp_sub]; rfl

theorem readOp_rip (s : MState) (n : Nat) (o : Operand) : readOp { s with rip := n } o = readOp s o := by
  cases o <;> rfl

theorem readOp_rsp0 (s : MState) : s.mem.read64 (s.regs rsp).toNat = readOp s (.mem rsp 0) := by
  simp [readOp, ea]

set_option maxRecDepth 20000 in
theorem absStep_sound (hF : FrameOk S W U) {A0 A' : Abs} {s0 : MState} {i : Insn} {next : Nat} {ps : List Prop}
    (h : Holds S W A0 s0) (hs : absStep S W U i next A0 = some (A', ps)) (hp : AllP ps) :
    ∃ s', step i next s0 = some s' ∧ Holds S W A' s' := by
  have hA := h.withRip next
  cases i with
  | aluMR op rm r =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.bind_eq_some_iff] at hs
    obtain ⟨⟨x, p1⟩, hx, y, hy, hs⟩ := hs
    unfold step; dsimp only
    split at hs
    · rename_i v A1 he
      simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hs
      obtain ⟨⟨A2, p2⟩, hw, rfl, rfl⟩ := hs
      rw [AllP.append] at hp
      rw [rdV_sound hF hA hx hp.1, hA.regs r y hy, alu_eq _ _ _ _ { A0 with rip := next }, he]
      exact ⟨_, rfl, wrV_sound hF (hA.alu' he) hw hp.2⟩
    · rename_i A1 he
      simp only [Option.some.injEq, Prod.mk.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      rw [rdV_sound hF hA hx hp, hA.regs r y hy, alu_eq _ _ _ _ { A0 with rip := next }, he]
      exact ⟨_, rfl, hA.alu' he⟩
  | aluRM op r rm =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.bind_eq_some_iff] at hs
    obtain ⟨x, hx, ⟨y, p1⟩, hy, hs⟩ := hs
    unfold step; dsimp only
    split at hs
    · rename_i v A1 he
      simp only [Option.some.injEq, Prod.mk.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      rw [hA.regs r x hx, rdV_sound hF hA hy hp, alu_eq _ _ _ _ { A0 with rip := next }, he]
      exact ⟨_, rfl, (hA.alu' he).set r (.v v)⟩
    · rename_i A1 he
      simp only [Option.some.injEq, Prod.mk.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      rw [hA.regs r x hx, rdV_sound hF hA hy hp, alu_eq _ _ _ _ { A0 with rip := next }, he]
      exact ⟨_, rfl, hA.alu' he⟩
  | aluMI op rm imm =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.bind_eq_some_iff] at hs
    obtain ⟨⟨x, p1⟩, hx, hs⟩ := hs
    unfold step; dsimp only
    split at hs
    · rename_i v A1 he
      simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hs
      obtain ⟨⟨A2, p2⟩, hw, rfl, rfl⟩ := hs
      rw [AllP.append] at hp
      rw [rdV_sound hF hA hx hp.1, alu_eq _ _ _ _ { A0 with rip := next }, he]
      have := wrV_sound hF (hA.alu' he) hw hp.2
      rw [aluVal_eval he] at this
      exact ⟨_, rfl, this⟩
    · rename_i A1 he
      simp only [Option.some.injEq, Prod.mk.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      rw [rdV_sound hF hA hx hp, alu_eq _ _ _ _ { A0 with rip := next }, he]
      exact ⟨_, rfl, hA.alu' he⟩
  | movMR rm r =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.bind_eq_some_iff] at hs
    obtain ⟨x, hx, hw⟩ := hs
    unfold step; dsimp only
    rw [hA.regs r x hx]
    exact ⟨_, rfl, wrV_sound hF hA hw hp⟩
  | movRM r rm =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hs
    obtain ⟨⟨x, p1⟩, hx, rfl, rfl⟩ := hs
    unfold step; dsimp only
    rw [rdV_sound hF hA hx hp]
    exact ⟨_, rfl, hA.set r x⟩
  | movImm r imm =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.some.injEq, Prod.mk.injEq] at hs
    obtain ⟨rfl, rfl⟩ := hs
    unfold step; dsimp only
    exact ⟨_, rfl, hA.set r (.v imm)⟩
  | push rm =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.bind_eq_some_iff] at hs
    obtain ⟨⟨x, p1⟩, hx, hs⟩ := hs
    split at hs
    · rename_i c hc
      simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hs
      obtain ⟨⟨A2, p2⟩, hw, rfl, rfl⟩ := hs
      rw [AllP.append] at hp
      unfold step; dsimp only
      rw [push_eq, rdV_sound hF hA hx hp.1, hA.regs rsp _ hc]
      simp only [Val.eval, fp_sub8]
      have := wrV_sound hF (hA.set rsp (.fp (c - 8))) hw hp.2
      exact ⟨_, rfl, this⟩
    · exact absurd hs (by simp)
  | pop r =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.bind_eq_some_iff] at hs
    obtain ⟨⟨x, p1⟩, hx, hs⟩ := hs
    split at hs
    · rename_i c hc
      simp only [Option.some.injEq, Prod.mk.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      unfold step; dsimp only
      rw [readOp_rsp0]
      have hr := rdV_sound hF hA hx hp
      rw [readOp_rip] at hr
      rw [hr, h.regs rsp _ hc]
      simp only [Val.eval, fp_add8]
      exact ⟨_, rfl, (hA.set rsp (.fp (c + 8))).set r x⟩
    · exact absurd hs (by simp)
  | setcc cc r =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hs
    obtain ⟨x, hx, rfl, rfl⟩ := hs
    unfold step; dsimp only
    rw [hA.regs r x hx, cond_eq hA cc]
    exact ⟨_, rfl, hA.set r _⟩
  | movzx8 r src =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hs
    obtain ⟨x, hx, rfl, rfl⟩ := hs
    unfold step; dsimp only
    rw [hA.regs src x hx]
    exact ⟨_, rfl, hA.set r _⟩
  | jcc cc rel =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.some.injEq, Prod.mk.injEq] at hs
    obtain ⟨rfl, rfl⟩ := hs
    simp only [AllP, and_true] at hp
    unfold step; dsimp only
    rw [cond_eq hA cc, hp]
    exact ⟨_, rfl, hA⟩
  | jmp rel =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.some.injEq, Prod.mk.injEq] at hs
    obtain ⟨rfl, rfl⟩ := hs
    unfold step; dsimp only
    exact ⟨_, rfl, hA.withRip _⟩
  | ret =>
    unfold absStep at hs; dsimp only at hs
    simp only [Option.bind_eq_some_iff] at hs
    obtain ⟨⟨x, p1⟩, hx, hs⟩ := hs
    split at hs
    · rename_i c hc
      simp only [Option.some.injEq, Prod.mk.injEq] at hs
      obtain ⟨rfl, rfl⟩ := hs
      unfold step; dsimp only
      rw [readOp_rsp0]
      have hr := rdV_sound hF hA hx hp
      rw [readOp_rip] at hr
      rw [hr, h.regs rsp _ hc]
      simp only [Val.eval, fp_add8]
      exact ⟨_, rfl, (hA.set rsp (.fp (c + 8))).withRip _⟩
    · exact absurd hs (by simp)
  | inc rm => unfold absStep at hs; exact absurd hs (by simp)
  | dec rm => unfold absStep at hs; exact absurd hs (by simp)
  | call rel => unfold absStep at hs; exact absurd hs (by simp)
  | ud2 => unfold absStep at hs; exact absurd hs (by simp)
  | bswap r => unfold absStep at hs; exact absurd hs (by simp)
  | shiftI op rm cnt => unfold absStep at hs; exact absurd hs (by simp)
  | shiftCL op rm => unfold absStep at hs; exact absurd hs (by simp)

set_option maxRecDepth 20000 in
/-- The executor's run is a run of the code. -/
theorem absRun_sound (hF : FrameOk S W U) (c : Code) :
    ∀ (n : Nat) (A A' : Abs) (s : MState) (ps : List Prop), Holds S W A s → absRun S W U c n A = some (A', ps) →
      AllP ps → ∃ k s', exec c k s = some s' ∧ Holds S W A' s'
  | 0, A, A', s, ps, h, hr, _ => by
    simp only [absRun, Option.some.injEq, Prod.mk.injEq] at hr
    obtain ⟨rfl, rfl⟩ := hr
    exact ⟨0, s, rfl, h⟩
  | n + 1, A, A', s, ps, h, hr, hp => by
    unfold absRun at hr
    split at hr
    · simp only [Option.some.injEq, Prod.mk.injEq] at hr
      obtain ⟨rfl, rfl⟩ := hr
      exact ⟨0, s, rfl, h⟩
    · rename_i i len hf
      split at hr
      · simp only [Option.some.injEq, Prod.mk.injEq] at hr
        obtain ⟨rfl, rfl⟩ := hr
        exact ⟨0, s, rfl, h⟩
      · split at hr
        · exact absurd hr (by simp)
        · rename_i A1 ps1 hst
          simp only [Option.map_eq_some_iff, Prod.mk.injEq] at hr
          obtain ⟨⟨A2, qs⟩, hrun, rfl, rfl⟩ := hr
          rw [AllP.append] at hp
          obtain ⟨s1, hs1, h1⟩ := absStep_sound hF h hst hp.1
          obtain ⟨k, s', hk, h'⟩ := absRun_sound hF c n A1 A2 s1 qs h1 hrun hp.2
          refine ⟨k + 1, s', ?_, h'⟩
          simp only [exec, h.rip, hf]
          rw [hs1]
          exact hk

/-- absRun_sound for a run whose result simp computes: the run's result, if any, describes a state exec reaches
once its propositions hold. -/
theorem absRun_sound' (hF : FrameOk S W U) (c : Code) (n : Nat) {A : Abs} {s : MState} (h : Holds S W A s) :
    match absRun S W U c n A with
    | some (A', ps) => AllP ps → ∃ k s', exec c k s = some s' ∧ Holds S W A' s'
    | none => True := by
  split
  · rename_i A' ps hr
    exact absRun_sound hF c n A A' s ps h hr
  · trivial

end

end Tl0.X86.Sym

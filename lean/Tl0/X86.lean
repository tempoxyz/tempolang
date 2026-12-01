/-
  A model of the x86-64 subset tl0c emits for straight-line code and its
  calls, over the memory of Tl0/Semantics.lean (bytes by address,
  little-endian 64-bit reads and writes), and the statement that tl0c's
  code for a function refines the function's tl0 semantics (Refines).

  The model reads the code bytes themselves: decodeSeg decodes a segment
  (a base address and its bytes) by a linear sweep, refusing every byte
  sequence outside the subset (it never guesses), and exec runs the
  decoded instructions from rip until rip leaves the code (a return to
  the caller, a jump to the trap) or an instruction has no meaning here
  (then there is no run, and no theorem). Each form follows the Intel SDM,
  volume 2:

  * 64-bit operand size (REX.W) for ALU, mov, inc and dec; push and pop are
    64-bit; the two 32-bit forms tl0c uses, mov r32, imm32 (B8+r) and
    movzx r32, r8 (0F B6, register source), zero the upper half;
  * ModRM: a register, [base], [base + disp8] or [base + disp32], with a
    SIB index register scaled by 1, 2, 4 or 8 (rax .. rdi but rsp: no
    REX.X), no RIP-relative address;
  * bswap r64 reverses the register's eight bytes;
  * add, or, and, sub, xor and cmp set CF, ZF, SF and OF; inc and dec leave
    CF alone; setcc writes a register's low byte;
  * shl, shr and sar (C1 /4, /5, /7 by imm8, D1 by 1, D3 by cl) mask the
    count to 6 bits; a count of 0 changes nothing, else CF is the last bit
    shifted out, ZF and SF follow the result, OF is defined for a count of
    1 only (shl: the result's sign xor CF, shr: the operand's sign, sar: 0)
    and is shiftOF, an opaque function, for larger counts (the SDM leaves
    it undefined: no proof can depend on its value);
  * jcc, jmp and call take a rel8 or rel32 from the next instruction;
    push, pop, call and ret move rsp by 8; ud2 has no successor.

  Not modelled (an instruction that needs them has no meaning here, so no
  proof about it can exist): PF and AF, prefixes other than REX, memory
  faults (the statement's contract says which memory a run touches), and
  code that writes its own code (code is not part of mem: tl0c's text
  segment is read-only).
-/
import Tl0.Logic

namespace Tl0.X86
open Tl0

/-! ## Registers, flags, state -/

/-- The general registers by their encoding: rax 0, rcx 1, rdx 2, rbx 3,
rsp 4, rbp 5, rsi 6, rdi 7, r8 .. r15 8 .. 15. -/
abbrev Reg := Fin 16

abbrev rax : Reg := 0
abbrev rcx : Reg := 1
abbrev rdx : Reg := 2
abbrev rbx : Reg := 3
abbrev rsp : Reg := 4
abbrev rbp : Reg := 5
abbrev rsi : Reg := 6
abbrev rdi : Reg := 7
abbrev r10 : Reg := 10

structure MState where
  regs : Reg → Word
  mem : Mem
  cf : Bool
  zf : Bool
  sf : Bool
  of : Bool
  rip : Nat

def MState.set (s : MState) (r : Reg) (v : Word) : MState :=
  { s with regs := fun x => if x = r then v else s.regs x }

/-! ## Instructions -/

/-- A ModRM operand: a register or the memory at [base + disp]. -/
inductive Operand where
  | reg (r : Reg)
  | mem (base : Reg) (disp : Word)
  /-- [base + idx * 2^sh + disp] (a SIB byte with an index register) -/
  | memx (base idx : Reg) (sh : Nat) (disp : Word)
  deriving DecidableEq, Repr

inductive AluOp where
  | add | or | and | sub | xor | cmp
  deriving DecidableEq, Repr

inductive ShiftOp where
  | shl | shr | sar
  deriving DecidableEq, Repr

inductive Cond where
  | o | no | b | ae | e | ne | be | a | s | ns | l | ge | le | g
  deriving DecidableEq, Repr

inductive Insn where
  /-- op r/m64, r64 -/
  | aluMR (op : AluOp) (rm : Operand) (r : Reg)
  /-- op r64, r/m64 -/
  | aluRM (op : AluOp) (r : Reg) (rm : Operand)
  /-- op r/m64, imm (sign-extended to 64 bits) -/
  | aluMI (op : AluOp) (rm : Operand) (imm : Word)
  /-- mov r/m64, r64 -/
  | movMR (rm : Operand) (r : Reg)
  /-- mov r64, r/m64 -/
  | movRM (r : Reg) (rm : Operand)
  /-- mov r32, imm32 or mov r64, imm64 (the value already zero-extended) -/
  | movImm (r : Reg) (imm : Word)
  | push (rm : Operand)
  | pop (r : Reg)
  | inc (rm : Operand)
  | dec (rm : Operand)
  /-- setcc r8: the low byte of r -/
  | setcc (c : Cond) (r : Reg)
  /-- movzx r32, r8: the low byte of src, zero-extended -/
  | movzx8 (r : Reg) (src : Reg)
  /-- bswap r64: the eight bytes of r reversed -/
  | bswap (r : Reg)
  | jcc (c : Cond) (rel : Int)
  | jmp (rel : Int)
  | call (rel : Int)
  | ret
  | ud2
  /-- shl/shr/sar r/m64 by an immediate count (C1 ib, D1: 1) -/
  | shiftI (op : ShiftOp) (rm : Operand) (cnt : Nat)
  /-- shl/shr/sar r/m64 by cl (D3) -/
  | shiftCL (op : ShiftOp) (rm : Operand)
  deriving DecidableEq, Repr

/-! ## Decoding -/

/-- The little-endian n-byte number at i. -/
def leN (bs : List Nat) (i : Nat) : Nat → Option Nat
  | 0 => some 0
  | n + 1 =>
    match bs[i]?, leN bs (i + 1) n with
    | some b, some r => if b < 256 then some (b + 256 * r) else none
    | _, _ => none

def sext (bits : Nat) (v : Nat) : Int := if v < 2 ^ (bits - 1) then v else (v : Int) - 2 ^ bits

def toReg (n : Nat) : Reg := ⟨n % 16, Nat.mod_lt _ (by decide)⟩

/-- The memory operand [base + disp] whose displacement starts at k, by mod. -/
def dispOp (bs : List Nat) (md base k i : Nat) : Option (Operand × Nat) :=
  if md = 0 then some (.mem (toReg base) 0, k - i)
  else if md = 1 then (leN bs k 1).map fun d => (.mem (toReg base) (BitVec.ofInt 64 (sext 8 d)), k + 1 - i)
  else (leN bs k 4).map fun d => (.mem (toReg base) (BitVec.ofInt 64 (sext 32 d)), k + 4 - i)

/-- The ModRM operand at i (REX's R and B bits given): the reg field, the
operand and its length in bytes (ModRM, SIB and displacement). -/
def modrm (bs : List Nat) (i : Nat) (rexR rexB : Nat) : Option (Nat × Operand × Nat) :=
  match bs[i]? with
  | none => none
  | some m =>
    let md := m / 64
    let reg := (m / 8) % 8 + 8 * rexR
    let rm := m % 8
    if 256 ≤ m then none
    else if md = 3 then some (reg, .reg (toReg (rm + 8 * rexB)), 1)
    else if rm = 4 then
      -- SIB: an index register of 0 .. 7 but rsp (no REX.X), or none (100);
      -- no disp32-only form
      match bs[i + 1]? with
      | none => none
      | some sib =>
        if 256 ≤ sib ∨ (md = 0 ∧ sib % 8 = 5) then none
        else (dispOp bs md (sib % 8 + 8 * rexB) (i + 2) i).map fun (o, n) =>
          if (sib / 8) % 8 = 4 then (reg, o, n)
          else match o with
            | .mem b d => (reg, .memx b (toReg ((sib / 8) % 8)) (sib / 64) d, n)
            | o => (reg, o, n)
    else if md = 0 ∧ rm = 5 then none
    else (dispOp bs md (rm + 8 * rexB) (i + 1) i).map fun (o, n) => (reg, o, n)

def aluOf : Nat → Option AluOp
  | 0 => some .add | 1 => some .or | 4 => some .and | 5 => some .sub | 6 => some .xor | 7 => some .cmp
  | _ => none

def shiftOf : Nat → Option ShiftOp
  | 4 => some .shl | 5 => some .shr | 7 => some .sar
  | _ => none

def condOf : Nat → Option Cond
  | 0 => some .o | 1 => some .no | 2 => some .b | 3 => some .ae | 4 => some .e | 5 => some .ne
  | 6 => some .be | 7 => some .a | 8 => some .s | 9 => some .ns | 12 => some .l | 13 => some .ge
  | 14 => some .le | 15 => some .g
  | _ => none

/-- The instruction after an optional REX prefix (rex 0 when none) whose
opcode is at j; the length counts from j. -/
def decodeOp (bs : List Nat) (rex j : Nat) : Option (Insn × Nat) := do
  let w := (rex / 8) % 2
  let rR := (rex / 4) % 2
  let rB := rex % 2
  let op ← bs[j]?
  if w = 1 ∧ op < 64 ∧ op % 8 = 1 then do
    let a ← aluOf (op / 8)
    let (reg, rm, n) ← modrm bs (j + 1) rR rB
    return (.aluMR a rm (toReg reg), 1 + n)
  if w = 1 ∧ op < 64 ∧ op % 8 = 3 then do
    let a ← aluOf (op / 8)
    let (reg, rm, n) ← modrm bs (j + 1) rR rB
    return (.aluRM a (toReg reg) rm, 1 + n)
  if w = 1 ∧ op < 64 ∧ op % 8 = 5 then do
    let a ← aluOf (op / 8)
    let v ← leN bs (j + 1) 4
    return (.aluMI a (.reg rax) (BitVec.ofInt 64 (sext 32 v)), 5)
  if w = 1 ∧ (op = 0x81 ∨ op = 0x83) then do
    let (reg, rm, n) ← modrm bs (j + 1) rR rB
    let a ← aluOf (reg % 8)
    if op = 0x81 then do
      let v ← leN bs (j + 1 + n) 4
      return (.aluMI a rm (BitVec.ofInt 64 (sext 32 v)), 1 + n + 4)
    let v ← leN bs (j + 1 + n) 1
    return (.aluMI a rm (BitVec.ofInt 64 (sext 8 v)), 1 + n + 1)
  if w = 1 ∧ op = 0x89 then do
    let (reg, rm, n) ← modrm bs (j + 1) rR rB
    return (.movMR rm (toReg reg), 1 + n)
  if w = 1 ∧ op = 0x8b then do
    let (reg, rm, n) ← modrm bs (j + 1) rR rB
    return (.movRM (toReg reg) rm, 1 + n)
  if 0xb8 ≤ op ∧ op < 0xc0 then do
    if w = 1 then do
      let v ← leN bs (j + 1) 8
      return (.movImm (toReg (op - 0xb8 + 8 * rB)) (BitVec.ofNat 64 v), 9)
    let v ← leN bs (j + 1) 4
    return (.movImm (toReg (op - 0xb8 + 8 * rB)) (BitVec.ofNat 64 v), 5)
  if 0x50 ≤ op ∧ op < 0x58 then return (.push (.reg (toReg (op - 0x50 + 8 * rB))), 1)
  if 0x58 ≤ op ∧ op < 0x60 then return (.pop (toReg (op - 0x58 + 8 * rB)), 1)
  if op = 0xff then do
    let (reg, rm, n) ← modrm bs (j + 1) rR rB
    if reg % 8 = 6 then return (.push rm, 1 + n)
    if w = 1 ∧ reg % 8 = 0 then return (.inc rm, 1 + n)
    if w = 1 ∧ reg % 8 = 1 then return (.dec rm, 1 + n)
    none
  if w = 1 ∧ (op = 0xc1 ∨ op = 0xd1 ∨ op = 0xd3) then do
    let (reg, rm, n) ← modrm bs (j + 1) rR rB
    let sop ← shiftOf (reg % 8)
    if op = 0xc1 then do
      let v ← leN bs (j + 1 + n) 1
      return (.shiftI sop rm v, 1 + n + 1)
    if op = 0xd1 then return (.shiftI sop rm 1, 1 + n)
    return (.shiftCL sop rm, 1 + n)
  if rex = 0 ∧ op = 0xc3 then return (.ret, 1)
  if rex = 0 ∧ op = 0xe9 then do
    let v ← leN bs (j + 1) 4
    return (.jmp (sext 32 v), 5)
  if rex = 0 ∧ op = 0xeb then do
    let v ← leN bs (j + 1) 1
    return (.jmp (sext 8 v), 2)
  if rex = 0 ∧ op = 0xe8 then do
    let v ← leN bs (j + 1) 4
    return (.call (sext 32 v), 5)
  if rex = 0 ∧ 0x70 ≤ op ∧ op < 0x80 then do
    let c ← condOf (op - 0x70)
    let v ← leN bs (j + 1) 1
    return (.jcc c (sext 8 v), 2)
  if op = 0x0f then do
    let op2 ← bs[j + 1]?
    if rex = 0 ∧ op2 = 0x0b then return (.ud2, 2)
    if w = 1 ∧ 0xc8 ≤ op2 ∧ op2 < 0xd0 then return (.bswap (toReg (op2 - 0xc8 + 8 * rB)), 2)
    if rex = 0 ∧ 0x80 ≤ op2 ∧ op2 < 0x90 then do
      let c ← condOf (op2 - 0x80)
      let v ← leN bs (j + 2) 4
      return (.jcc c (sext 32 v), 6)
    if w = 0 ∧ 0x90 ≤ op2 ∧ op2 < 0xa0 then do
      let c ← condOf (op2 - 0x90)
      let (_, rm, n) ← modrm bs (j + 2) rR rB
      match rm with
      -- without REX, registers 4 .. 7 of a byte operand are ah .. bh: refused
      | .reg r => if rex = 0 ∧ 4 ≤ r.val then none else return (.setcc c r, 2 + n)
      | _ => none
    if w = 0 ∧ op2 = 0xb6 then do
      let (reg, rm, n) ← modrm bs (j + 2) rR rB
      match rm with
      | .reg r => if rex = 0 ∧ 4 ≤ r.val then none else return (.movzx8 (toReg reg) r, 2 + n)
      | _ => none
    none
  none

/-- The instruction at i and its length. A REX prefix with X set (an
index register) is refused. -/
def decode (bs : List Nat) (i : Nat) : Option (Insn × Nat) :=
  match bs[i]? with
  | none => none
  | some b0 =>
    if 64 ≤ b0 ∧ b0 < 80 then
      if (b0 / 2) % 2 = 1 then none
      else (decodeOp bs b0 (i + 1)).map fun (ins, n) => (ins, n + 1)
    else decodeOp bs 0 i

/-- Code: each instruction's address, the instruction and its length. -/
abbrev Code := List (Nat × Insn × Nat)

/-- A linear sweep from offset i of a segment at base, fuel instructions at most. -/
def sweep (bs : List Nat) (base : Nat) : Nat → Nat → Option Code
  | 0, _ => none
  | fuel + 1, i =>
    if i = bs.length then some []
    else
      match decode bs i with
      | none => none
      | some (ins, n) =>
        if n = 0 ∨ bs.length < i + n then none
        else (sweep bs base fuel (i + n)).map fun rest => (base + i, ins, n) :: rest

/-- A segment: code bytes at an address. -/
structure Seg where
  base : Nat
  bytes : List Nat

def decodeSeg (s : Seg) : Option Code := sweep s.bytes s.base (s.bytes.length + 1) 0

def decodeAll : List Seg → Option Code
  | [] => some []
  | s :: r =>
    match decodeSeg s, decodeAll r with
    | some c, some c' => some (c ++ c')
    | _, _ => none

def fetch (c : Code) (pc : Nat) : Option (Insn × Nat) := c.lookup pc

/-! ## Semantics -/

def ea (s : MState) (base : Reg) (disp : Word) : Nat := (s.regs base + disp).toNat

/-- The address [base + idx * 2^sh + disp], mod 2^64. -/
def eax (s : MState) (base idx : Reg) (sh : Nat) (disp : Word) : Nat :=
  (s.regs base + s.regs idx * BitVec.ofNat 64 (2 ^ sh) + disp).toNat

def readOp (s : MState) : Operand → Word
  | .reg r => s.regs r
  | .mem b d => s.mem.read64 (ea s b d)
  | .memx b x sh d => s.mem.read64 (eax s b x sh d)

def writeOp (s : MState) (o : Operand) (v : Word) : MState :=
  match o with
  | .reg r => s.set r v
  | .mem b d => { s with mem := s.mem.write64 (ea s b d) v }
  | .memx b x sh d => { s with mem := s.mem.write64 (eax s b x sh d) v }

def msb (v : Word) : Bool := decide (2 ^ 63 ≤ v.toNat)

/-- The flags of op on a and b, and its result (none for cmp, which writes nothing). -/
def alu (op : AluOp) (a b : Word) (s : MState) : Option Word × MState :=
  match op with
  | .add =>
    let r := a + b
    (some r, { s with cf := decide (2 ^ 64 ≤ a.toNat + b.toNat), zf := decide (r = 0), sf := msb r,
                      of := (msb a == msb b) && (msb r != msb a) })
  | .sub =>
    let r := a - b
    (some r, { s with cf := decide (a.toNat < b.toNat), zf := decide (r = 0), sf := msb r,
                      of := (msb a != msb b) && (msb r != msb a) })
  | .cmp =>
    let r := a - b
    (none, { s with cf := decide (a.toNat < b.toNat), zf := decide (r = 0), sf := msb r,
                    of := (msb a != msb b) && (msb r != msb a) })
  | .or => let r := a ||| b; (some r, { s with cf := false, of := false, zf := decide (r = 0), sf := msb r })
  | .and => let r := a &&& b; (some r, { s with cf := false, of := false, zf := decide (r = 0), sf := msb r })
  | .xor => let r := a ^^^ b; (some r, { s with cf := false, of := false, zf := decide (r = 0), sf := msb r })

def cond (s : MState) : Cond → Bool
  | .o => s.of | .no => !s.of | .b => s.cf | .ae => !s.cf | .e => s.zf | .ne => !s.zf
  | .be => s.cf || s.zf | .a => !s.cf && !s.zf | .s => s.sf | .ns => !s.sf
  | .l => s.sf != s.of | .ge => s.sf == s.of | .le => s.zf || s.sf != s.of | .g => !s.zf && s.sf == s.of

/-- A shift's result for a count c in 1 .. 63. -/
def shiftR (op : ShiftOp) (a : Word) (c : Nat) : Word :=
  match op with
  | .shl => a <<< c
  | .shr => a >>> c
  | .sar => a.sshiftRight c

/-- OF after a shift by more than 1, which the SDM leaves undefined: opaque,
so a proof holds whatever the processor leaves there. -/
opaque shiftOF : ShiftOp → Word → Nat → Bool

/-- shl/shr/sar of the operand rm by cnt (masked to 6 bits). -/
def shiftStep (op : ShiftOp) (rm : Operand) (cnt : Nat) (s : MState) : MState :=
  let c := cnt % 64
  if c = 0 then s
  else
    let a := readOp s rm
    let r := shiftR op a c
    let cf := match op with
      | .shl => a.getLsbD (64 - c)
      | .shr | .sar => a.getLsbD (c - 1)
    let of := if c = 1 then (match op with | .shl => msb r != cf | .shr => msb a | .sar => false)
      else shiftOF op a c
    writeOp { s with cf := cf, zf := decide (r = 0), sf := msb r, of := of } rm r

/-- BSWAP's result (SDM: DEST[7:0] ← TEMP[63:56], DEST[15:8] ← TEMP[55:48],
..., DEST[63:56] ← TEMP[7:0]; ++ puts its left operand in the high bits). -/
def bswapR (v : Word) : Word :=
  v.extractLsb' 0 8 ++ v.extractLsb' 8 8 ++ v.extractLsb' 16 8 ++ v.extractLsb' 24 8 ++
  v.extractLsb' 32 8 ++ v.extractLsb' 40 8 ++ v.extractLsb' 48 8 ++ v.extractLsb' 56 8

/-- The processor's byte swap is tl0's bswap. -/
theorem bswapR_eq (v : Word) : bswapR v = bswap64 v := rfl

def push64 (s : MState) (v : Word) : MState :=
  let sp := s.regs rsp - 8
  { (s.set rsp sp) with mem := s.mem.write64 sp.toNat v }

def jumpTo (next : Nat) (rel : Int) : Nat := ((next : Int) + rel).toNat

/-- One instruction from s, the next one at next; none when it has no meaning here. -/
def step (i : Insn) (next : Nat) (s0 : MState) : Option MState :=
  let s := { s0 with rip := next }
  match i with
  | .aluMR op rm r =>
    match alu op (readOp s rm) (s.regs r) s with
    | (some v, s') => some (writeOp s' rm v)
    | (none, s') => some s'
  | .aluRM op r rm =>
    match alu op (s.regs r) (readOp s rm) s with
    | (some v, s') => some (s'.set r v)
    | (none, s') => some s'
  | .aluMI op rm imm =>
    match alu op (readOp s rm) imm s with
    | (some v, s') => some (writeOp s' rm v)
    | (none, s') => some s'
  | .movMR rm r => some (writeOp s rm (s.regs r))
  | .movRM r rm => some (s.set r (readOp s rm))
  | .movImm r imm => some (s.set r imm)
  | .push rm => some (push64 s (readOp s rm))
  | .pop r =>
    let v := s.mem.read64 (s.regs rsp).toNat
    some ((s.set rsp (s.regs rsp + 8)).set r v)
  | .inc rm =>
    let a := readOp s rm
    let r := a + 1
    some (writeOp { s with zf := decide (r = 0), sf := msb r, of := decide (a.toNat = 2 ^ 63 - 1) } rm r)
  | .dec rm =>
    let a := readOp s rm
    let r := a - 1
    some (writeOp { s with zf := decide (r = 0), sf := msb r, of := decide (a.toNat = 2 ^ 63) } rm r)
  | .setcc c r => some (s.set r ((s.regs r &&& ~~~(0xff : Word)) ||| bool (cond s c)))
  | .movzx8 r src => some (s.set r (s.regs src &&& 0xff))
  | .bswap r => some (s.set r (bswapR (s.regs r)))
  | .jcc c rel => some (if cond s c then { s with rip := jumpTo next rel } else s)
  | .jmp rel => some { s with rip := jumpTo next rel }
  | .call rel => some { push64 s (BitVec.ofNat 64 next) with rip := jumpTo next rel }
  | .ret =>
    let v := s.mem.read64 (s.regs rsp).toNat
    some { (s.set rsp (s.regs rsp + 8)) with rip := v.toNat }
  | .ud2 => none
  | .shiftI op rm cnt => some (shiftStep op rm cnt s)
  | .shiftCL op rm => some (shiftStep op rm (s.regs rcx).toNat s)

/-- Run n steps, stopping early where rip leaves the code (the state
there); none when an instruction has no meaning here. A state whose rip is
still in the code is where the steps ran out: Returned asks for rip = the
caller's return address, which Refines puts outside the code. -/
def exec (c : Code) : Nat → MState → Option MState
  | 0, s => some s
  | n + 1, s =>
    match fetch c s.rip with
    | none => some s
    | some (i, len) =>
      match step i (s.rip + len) s with
      | none => none
      | some s' => exec c n s'

/-! ## tl0c's calling convention (src-tl/tl0c/gen.tl, "register arguments")

A function of 1 to 3 parameters takes them in registers, the last in rax,
the one before it in rcx, then rdx; one of more takes them all on the
stack, pushed in order (the first deepest), so at entry [rsp] is the
return address and [rsp + 8 (n - k)] the k-th of n. r10 holds the call
depth. The callee gives back rsp + 8 and every register but rax, rcx, rdx,
rsi and rdi. -/

/-- The register of argument k of n (n at most 3). -/
def argReg (n k : Nat) : Reg := if k + 1 = n then rax else if k + 2 = n then rcx else rdx

def Args (ms : MState) (vs : List Word) : Prop :=
  if vs.length ≤ 3 then ∀ k (h : k < vs.length), ms.regs (argReg vs.length k) = vs[k]
  else ∀ k (h : k < vs.length), ms.mem.read64 ((ms.regs rsp).toNat + 8 * (vs.length - k)) = vs[k]

/-- At entry: return address ra on the stack, depth dep in r10, the arguments passed. -/
def Entry (ms : MState) (vs : List Word) (ra : Nat) (dep : Nat) : Prop :=
  ms.mem.read64 (ms.regs rsp).toNat = BitVec.ofNat 64 ra ∧ ms.regs r10 = BitVec.ofNat 64 dep ∧ Args ms vs

def scratch (r : Reg) : Prop := r = rax ∨ r = rcx ∨ r = rdx ∨ r = rsi ∨ r = rdi

/-- The run returned to ra with value v: rsp popped, every register but the
scratch ones given back, and memory mem' everywhere but the K bytes below
the entry rsp (the callee's frame). -/
def Returned (ms ms' : MState) (ra : Nat) (v : Word) (mem' : Mem) (K : Nat) : Prop :=
  ms'.rip = ra ∧ ms'.regs rax = v ∧ ms'.regs rsp = ms.regs rsp + 8 ∧
  (∀ r, ¬ scratch r → r ≠ rsp → ms'.regs r = ms.regs r) ∧
  (∀ x, ¬ ((ms.regs rsp).toNat - K ≤ x ∧ x < (ms.regs rsp).toNat) → ms'.mem x = mem' x)

/-- [a, a + n) and [lo, hi) do not meet. -/
def Disjoint (a n lo hi : Nat) : Prop := a + n ≤ lo ∨ hi ≤ a

/-- The stack at entry: K bytes of frame below rsp, the return address
and the stack arguments above it, all within the address space, and no
byte of it inside an object the source may touch. -/
def StackOk (E : Env) (s : State) (ms : MState) (nargs K : Nat) : Prop :=
  let sp := (ms.regs rsp).toNat
  K ≤ sp ∧ sp + 8 * (nargs + 1) < 2 ^ 64 ∧
  ∀ a n, E.valid s a n = true → Disjoint a n (sp - K) (sp + 8 * (nargs + 1))

/-- tl0c's code for f (the segments segs: f and every function it calls,
as tl0c laid them out) refines f's tl0 semantics in E under the contract
Pre, with a frame of at most K bytes, at call depths below dmax:

* when Pre admits the state and arguments at a depth below dmax, f's call
  ends normally (no trap, no ub: the contract rules them out);
* when it ends normally with value v and state s', the machine, started
  at the first segment's first byte from any state that passes the arguments by tl0c's convention with the
  source's memory and a stack outside every object the source may touch,
  returns to the caller with rax = v, the callee-saved registers and rsp
  given back, and memory s'.mem outside its frame. -/
def Refines (E : Env) (f : String) (segs : List Seg) (Pre : State → List Word → Prop)
    (K dmax : Nat) : Prop :=
  ∃ c, decodeAll segs = some c ∧
  ∀ s vs, Pre s vs → s.depth < dmax →
    (∃ v s', EvC E f vs s v s') ∧
    ∀ v s', EvC E f vs s v s' →
    ∀ ms ra, segs.head?.map Seg.base = some ms.rip → Entry ms vs ra s.depth → ms.mem = s.mem →
      ra < 2 ^ 64 → fetch c ra = none →
      StackOk E s ms vs.length K →
      ∃ n ms', exec c n ms = some ms' ∧ Returned ms ms' ra v s'.mem K

/-- tl0c's @span contract on a function of np parameters: each span (parameter
k, n bytes) is n bytes the source may touch (in a global or the arena's handed-out
part) ending below 2^47, as mapped memory does: what the checker proves at every
checked call, and what tl0c's entry check tests where one is unproven (t0_span_entry). -/
def spanPre (E : Env) (np : Nat) (spans : List (Nat × Nat)) (s : State) (vs : List Word) : Prop :=
  vs.length = np ∧ ∀ p ∈ spans, ∀ h : p.1 < vs.length,
    E.valid s (vs[p.1]).toNat p.2 = true ∧ (vs[p.1]).toNat + p.2 < 2 ^ 47

end Tl0.X86

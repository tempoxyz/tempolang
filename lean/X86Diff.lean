/-
  The x86-64 model of Tl0/X86.lean against the processor (scripts/x86-diff.sh).

  N random instances of the instruction forms the decoder accepts, but
  control flow and anything naming rsp: ALU ops in their four encodings,
  mov, mov imm, inc, dec, setcc, movzx, bswap and shl/shr/sar by an
  immediate, by 1 and by cl, with register, [base + disp] and SIB
  [base + index * scale + disp] operands (the SIB, bswap and shift forms are
  weighted). Each instance gets random registers and flags (CF, ZF, SF, OF)
  and a 48-byte buffer of random bytes that its memory operand, if any,
  addresses (base and index are set so the address lands in it).

  The processor runs every instance in a static ELF written here: per
  instance, popfq the flags, mov imm64 into every register but rsp, the
  instruction's bytes, pushfq and push all sixteen registers, write them
  and the buffer to stdout. The model runs the same bytes through decodeSeg
  and exec from the same state. Compared: every register but rsp, CF, ZF,
  SF, OF (not OF after a shift by more than 1, which the SDM leaves
  undefined and the model leaves opaque) and the buffer.

    lake env lean --run X86Diff.lean OUT [N] [SEED] [plant]

  plant runs an inc rax after each instruction on the processor only: the
  run passes when every instance differs (the comparison sees a change).

  Exit 0 when every instance agrees and each of the forms SIB, bswap,
  shift by imm, shift by 1 and shift by cl ran at least N / 100 times.
-/
import Tl0.X86

open Tl0 Tl0.X86

namespace X86Diff

/-! ## Random instances -/

structure Rng where
  s : UInt64

abbrev G := StateM Rng

def xorshift (x0 : UInt64) : UInt64 :=
  let x1 : UInt64 := x0 ^^^ (x0 <<< (13 : UInt64))
  let x2 : UInt64 := x1 ^^^ (x1 >>> (7 : UInt64))
  x2 ^^^ (x2 <<< (17 : UInt64))

def next : G UInt64 := modifyGet fun g =>
  let x := xorshift g.s
  (x, Rng.mk x)

def below (n : Nat) : G Nat := do
  let x ← next
  return x.toNat % n

/-- A register value, with the edges (0, 1, -1, the sign bit, small counts) often. -/
def word : G Nat := do
  let k ← below 10
  match k with
  | 0 => return 0
  | 1 => return 1
  | 2 => return 2 ^ 64 - 1
  | 3 => return 2 ^ 63
  | 4 => return 2 ^ 63 - 1
  | 5 => below 130
  | 6 => do
    let d ← below 130
    return 2 ^ 64 - 1 - d
  | _ => do
    let x ← next
    return x.toNat

def le (n v : Nat) : List Nat := (List.range n).map fun i => v / 256 ^ i % 256

/-- A ModRM byte with reg field reg, and its SIB byte and displacement: a
register operand only when regOnly, else any mode, half of the memory ones
with a SIB byte. -/
def modrm (reg : Nat) (regOnly : Bool) : G (List Nat) := do
  let md ← if regOnly then pure 3 else below 4
  let bias ← below 2
  let rm0 ← below 8
  let rm := if md != 3 && bias == 0 then 4 else rm0
  let sb ← below 256
  let sib := if md != 3 && rm == 4 then [sb] else []
  let d1 ← below 256
  let d4 ← below (2 ^ 32)
  let disp := if md == 1 then le 1 d1 else if md == 2 then le 4 d4 else []
  return [md * 64 + reg * 8 + rm] ++ sib ++ disp

def rexW (r b : Nat) : Nat := 0x48 + 4 * r + b

/-- A shift's count byte: 0, 1, below 64 or any. -/
def count : G Nat := do
  let k ← below 4
  match k with
  | 0 => return 0
  | 1 => return 1
  | 2 => below 64
  | _ => below 256

/-- Bytes of one instruction of a form the decoder may accept. -/
def insn : G (List Nat) := do
  let r ← below 2
  let b ← below 2
  let reg ← below 8
  let op ← below 8
  let sh ← below 3
  let sreg := if sh == 0 then 4 else if sh == 1 then 5 else 7
  let fam ← below 16
  let m ← modrm reg false
  let mr ← modrm reg true
  let ms ← modrm sreg false
  let mi ← modrm (op % 2) false
  let i4 ← below (2 ^ 32)
  let i1 ← below 256
  let i8 ← word
  let pre ← below 2
  let cc ← below 16
  let c ← count
  match fam with
  | 0 => return [rexW r b, op * 8 + 1] ++ m
  | 1 => return [rexW r b, op * 8 + 3] ++ m
  | 2 => return [rexW r b, op * 8 + 5] ++ le 4 i4
  | 3 => return [rexW r b, 0x81] ++ m ++ le 4 i4
  | 4 => return [rexW r b, 0x83] ++ m ++ le 1 i1
  | 5 => return [rexW r b, 0x89] ++ m
  | 6 => return [rexW r b, 0x8b] ++ m
  | 7 => return (if pre == 0 then [rexW 0 b, 0xb8 + reg] ++ le 8 i8
                 else (if b == 1 then [0x41] else []) ++ [0xb8 + reg] ++ le 4 i4)
  | 8 => return [rexW r b, 0xff] ++ mi
  | 9 => return (if pre == 0 then [] else [0x40 + b]) ++ [0x0f, 0x90 + cc] ++ mr
  | 10 => return (if pre == 0 then [] else [0x40 + 4 * r + b]) ++ [0x0f, 0xb6] ++ mr
  | 11 => return [rexW 0 b, 0x0f, 0xc8 + reg]
  | 12 => return [rexW r b, 0xc1] ++ ms ++ [c]
  | 13 => return [rexW r b, 0xc1] ++ ms ++ [c]
  | 14 => return [rexW r b, 0xd1] ++ ms
  | _ => return [rexW r b, 0xd3] ++ ms

def opRegs : Operand → List Nat
  | .reg r => [r.val]
  | .mem b _ => [b.val]
  | .memx b x _ _ => [b.val, x.val]

/-- The registers an instruction names (rsp, 4, for the forms not run here). -/
def regsOf : Insn → List Nat
  | .aluMR _ rm r => r.val :: opRegs rm
  | .aluRM _ r rm => r.val :: opRegs rm
  | .aluMI _ rm _ => opRegs rm
  | .movMR rm r => r.val :: opRegs rm
  | .movRM r rm => r.val :: opRegs rm
  | .movImm r _ => [r.val]
  | .inc rm => opRegs rm
  | .dec rm => opRegs rm
  | .setcc _ r => [r.val]
  | .movzx8 r s => [r.val, s.val]
  | .bswap r => [r.val]
  | .shiftI _ rm _ => opRegs rm
  | .shiftCL _ rm => 1 :: opRegs rm
  | _ => [4]

def memOf : Operand → Option Operand
  | .reg _ => none
  | o => some o

/-- The instruction's memory operand, if it has one. -/
def memOp : Insn → Option Operand
  | .aluMR _ rm _ => memOf rm
  | .aluRM _ _ rm => memOf rm
  | .aluMI _ rm _ => memOf rm
  | .movMR rm _ => memOf rm
  | .movRM _ rm => memOf rm
  | .inc rm => memOf rm
  | .dec rm => memOf rm
  | .shiftI _ rm _ => memOf rm
  | .shiftCL _ rm => memOf rm
  | _ => none

/-- The form classes the test must cover. -/
def classes (i : Insn) : List String :=
  (match memOp i with | some (.memx ..) => ["sib"] | _ => []) ++
  (match i with
   | .bswap _ => ["bswap"]
   | .shiftI _ _ 1 => ["shift-1"]
   | .shiftI .. => ["shift-imm"]
   | .shiftCL .. => ["shift-cl"]
   | _ => [])

def MSIZE : Nat := 48

structure Inst where
  code : List Nat
  ins : Insn
  regs : Array Nat
  flags : Nat
  mem : List Nat
  off : Nat
  idx : Nat

instance : Inhabited Inst := ⟨{ code := [], ins := .ret, regs := #[], flags := 0, mem := [], off := 0, idx := 0 }⟩

def gen (n : Nat) : G (Array Inst) := do
  let mut acc : Array Inst := #[]
  for _ in [0:n * 40] do
    if acc.size ≥ n then break
    let code ← insn
    let regs ← (List.range 16).mapM fun _ => word
    let f ← below 16
    let mem ← (List.range MSIZE).mapM fun _ => below 256
    let off ← below (MSIZE - 9)
    let idx ← below 40
    match decode code 0 with
    | some (ins, len) =>
      if len == code.length && (decodeSeg { base := 0, bytes := code }).isSome && !(regsOf ins).contains 4 then
        let flags := (f % 2) + (f / 2 % 2) * 64 + (f / 4 % 2) * 128 + (f / 8 % 2) * 2048
        acc := acc.push { code, ins, regs := regs.toArray, flags, mem, off, idx }
    | none => pure ()
  return acc

/-! ## Placing the memory operand in the buffer at M -/

/-- The inverse of an odd k mod 2^64 (Newton's iteration). -/
def inv64 (k : Nat) : Nat := Id.run do
  let mut x := k
  for _ in [0:7] do
    x := x * ((2 + 2 ^ 64 - k * x % 2 ^ 64) % 2 ^ 64) % 2 ^ 64
  return x

def place (i : Inst) (M : Nat) : Array Nat :=
  let t := fun (d : Word) => (M + i.off + 2 ^ 64 - d.toNat) % 2 ^ 64
  match memOp i.ins with
  | some (.mem b d) => i.regs.set! b.val (t d)
  | some (.memx b x sh d) =>
    if b == x then
      let k := 1 + 2 ^ sh
      let v := if k % 2 == 1 then t d * inv64 k % 2 ^ 64 else (t d + t d % 2) / 2
      i.regs.set! b.val v
    else
      (i.regs.set! x.val i.idx).set! b.val ((t d + 2 ^ 64 * 16 - i.idx * 2 ^ sh) % 2 ^ 64)
  | _ => i.regs

/-! ## The processor: a static ELF -/

def V : Nat := 0x400000
def CODE : Nat := 128

def movImm64 (r v : Nat) : List Nat := [0x48 + (if r ≥ 8 then 1 else 0), 0xb8 + r % 8] ++ le 8 v

/-- One instance's code; plant adds an inc rax after the instruction, which
the model does not run, so every instance must differ. -/
def block (i : Inst) (regs : Array Nat) (M : Nat) (plant := false) : List Nat :=
  [0x68] ++ le 4 (i.flags + 2) ++ [0x9d] ++
  (((List.range 16).filter (· != 4)).map fun r => movImm64 r regs[r]!).flatten ++
  i.code ++ (if plant then [0x48, 0xff, 0xc0] else []) ++
  [0x9c] ++ ((List.range 16).map fun r => if r < 8 then [0x50 + r] else [0x41, 0x50 + r - 8]).flatten ++
  [0xb8, 1, 0, 0, 0, 0xbf, 1, 0, 0, 0, 0x48, 0x89, 0xe6, 0xba, 136, 0, 0, 0, 0x0f, 0x05] ++
  [0x48, 0x81, 0xc4, 136, 0, 0, 0] ++
  [0xb8, 1, 0, 0, 0, 0xbf, 1, 0, 0, 0, 0x48, 0xbe] ++ le 8 M ++ [0xba] ++ le 4 MSIZE ++ [0x0f, 0x05]

/-- Every block's length does not depend on its buffer's address. -/
def blockLen (i : Inst) (plant : Bool) : Nat := (block i i.regs 0 plant).length

def exitCode : List Nat := [0xb8, 60, 0, 0, 0, 0x31, 0xff, 0x0f, 0x05]

def elfFile (body : List Nat) : List Nat :=
  let size := CODE + body.length
  let ident := [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0] ++ List.replicate 8 0
  let ehdr := ident ++ le 2 2 ++ le 2 0x3e ++ le 4 1 ++ le 8 (V + CODE) ++ le 8 64 ++ le 8 0 ++
    le 4 0 ++ le 2 64 ++ le 2 56 ++ le 2 1 ++ le 2 64 ++ le 2 0 ++ le 2 0
  let phdr := le 4 1 ++ le 4 7 ++ le 8 0 ++ le 8 V ++ le 8 V ++ le 8 size ++ le 8 size ++ le 8 0x1000
  ehdr ++ phdr ++ List.replicate (CODE - 120) 0 ++ body

/-! ## The model -/

def A : Nat := 0x10000

def flag (f bit : Nat) : Bool := f / 2 ^ bit % 2 == 1

def model (i : Inst) (regs : Array Nat) (M : Nat) : Option MState :=
  let mem : Mem := fun a => if M ≤ a && a < M + MSIZE then BitVec.ofNat 8 (i.mem.getD (a - M) 0) else 0
  let s : MState := { regs := fun r => BitVec.ofNat 64 (regs[r.val]!), mem,
                      cf := flag i.flags 0, zf := flag i.flags 6, sf := flag i.flags 7,
                      of := flag i.flags 11, rip := A }
  match decodeSeg { base := A, bytes := i.code } with
  | some c => exec c 1 s
  | none => none

def hex (l : List Nat) : String :=
  " ".intercalate (l.map fun b => let s := String.ofList (Nat.toDigits 16 b); if s.length < 2 then "0" ++ s else s)

def rd64 (bs : ByteArray) (o : Nat) : Nat :=
  (List.range 8).foldl (fun acc k => acc + (bs.get! (o + k)).toNat * 256 ^ k) 0

/-- The differences between the model's state and the processor's dump at o. -/
def compare (i : Inst) (regs : Array Nat) (M : Nat) (bs : ByteArray) (o : Nat) : List String :=
  match model i regs M with
  | none => ["the model has no run"]
  | some s =>
    let hwReg := fun (r : Nat) => rd64 bs (o + 8 * (15 - r))
    let hf := rd64 bs (o + 128)
    let cnt := match i.ins with
      | .shiftI _ _ c => c % 64
      | .shiftCL _ _ => regs[1]! % 64
      | _ => 0
    let rs := ((List.range 16).filter (· != 4)).filterMap fun r =>
      let mv := (s.regs (toReg r)).toNat
      if mv == hwReg r then none else some s!"r{r}: model {mv}, processor {hwReg r}"
    let fl := [("CF", s.cf, 0), ("ZF", s.zf, 6), ("SF", s.sf, 7), ("OF", s.of, 11)].filterMap fun (nm, mv, bit) =>
      if nm == "OF" && cnt > 1 then none
      else if mv == flag hf bit then none else some s!"{nm}: model {mv}, processor {flag hf bit}"
    let ms := (List.range MSIZE).filterMap fun k =>
      let mv := (s.mem (M + k)).toNat
      let hv := (bs.get! (o + 136 + k)).toNat
      if mv == hv then none else some s!"buffer byte {k}: model {mv}, processor {hv}"
    rs ++ fl ++ ms

def CHUNK : Nat := 400

def main (args : List String) : IO UInt32 := do
  let out := args.getD 0 "x86diff"
  let n := (args.getD 1 "3000").toNat!
  let seed := (args.getD 2 "1").toNat!
  let plant := args.getD 3 "" == "plant"
  IO.FS.createDirAll out
  let (insts, _) := (gen n).run ⟨UInt64.ofNat (seed * 2654435761 + 88172645463325252)⟩
  let mut bad : Nat := 0
  let mut cover : List (String × Nat) := []
  let mut k : Nat := 0
  for start in List.range ((insts.size + CHUNK - 1) / CHUNK) do
    let chunk := insts.extract (start * CHUNK) (start * CHUNK + CHUNK)
    let codeLen := chunk.foldl (fun a i => a + blockLen i plant) 0 + exitCode.length
    let dataAt := V + CODE + codeLen
    let ms := (List.range chunk.size).map fun j => dataAt + j * MSIZE
    let placed := (List.range chunk.size).map fun j => place chunk[j]! ms[j]!
    let code := ((List.range chunk.size).map fun j => block chunk[j]! placed[j]! ms[j]! plant).flatten ++ exitCode
    let data := (chunk.toList.map (·.mem)).flatten
    let path := s!"{out}/x86diff{start}.elf"
    IO.FS.writeBinFile path (ByteArray.mk ((elfFile (code ++ data)).map (·.toUInt8)).toArray)
    let _ ← IO.Process.output { cmd := "chmod", args := #["+x", path] }
    let child ← IO.Process.spawn { cmd := path, stdout := .piped, stderr := .null }
    let bs ← child.stdout.readBinToEnd
    let rc ← child.wait
    let per := 136 + MSIZE
    if rc != 0 || bs.size != chunk.size * per then
      IO.println s!"x86-diff: FAIL {path} exited {rc} with {bs.size} bytes, not {chunk.size * per}"
      return 1
    for j in List.range chunk.size do
      let i := chunk[j]!
      for c in classes i.ins do
        cover := match cover.lookup c with
          | some m => (c, m + 1) :: cover.filter (·.1 != c)
          | none => (c, 1) :: cover
      let d := compare i placed[j]! ms[j]! bs (j * per)
      unless d.isEmpty do
        bad := bad + 1
        if bad ≤ 20 && !plant then
          IO.println s!"x86-diff: DIVERGE {hex i.code} ({repr i.ins}): {", ".intercalate d}"
      k := k + 1
  if plant then
    IO.println s!"x86-diff: planted inc rax: {bad} of {k} instances differ"
    return (if bad == k && k == n then 0 else 1)
  let need := n / 100
  let names := ["sib", "bswap", "shift-imm", "shift-1", "shift-cl"]
  let cov := ", ".intercalate (names.map fun c => s!"{c} {(cover.lookup c).getD 0}")
  let thin := names.filter fun c => (cover.lookup c).getD 0 < need
  IO.println s!"x86-diff: {k} instances run on the processor and by the model, {bad} differ; forms: {cov}"
  if bad != 0 then return 1
  if !thin.isEmpty then
    IO.println s!"x86-diff: FAIL fewer than {need} instances of {", ".intercalate thin}"
    return 1
  IO.println "x86-diff: ok"
  return 0

end X86Diff

def main (args : List String) : IO UInt32 := X86Diff.main args

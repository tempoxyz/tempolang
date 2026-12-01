/-
  tl0's core syntax: the subset of tl0 (docs/ARCHITECTURE.md, "tl0") this
  semantics covers. Values are u64 words; storage is u8 and u64 (scalars
  and fixed arrays as globals, raw bytes through load8/load64/store8/
  store64 in the arena); functions take and return words; loops carry
  fuel. Structs, arrays of arrays and arrays of structs are globals of
  .agg type, reached through element and field addresses (Intr.elem,
  Intr.field) under load8/load64/store8/store64; initialized globals carry
  their bytes; enums are numbers (Intr.variant, Intr.cast) and a match is
  the if/else chain tl0c's enum.tl rewrites it to (Intr.mark). Out of the
  core: read/mmap/argv/mprotect/call2/syscall6/arena_reserve/rdtsc, consts
  (the parser folds them to numbers), and the Rust-style sugar (tl0c
  desugars it before codegen).
-/
namespace Tl0

/-- A tl0 value. BitVec 64, as Janus's W64, so x86 refinement proofs share it. -/
abbrev Word := BitVec 64

inductive Scalar where
  | u8
  | u64
  deriving Repr, BEq, DecidableEq, Inhabited

def Scalar.size : Scalar → Nat
  | .u8 => 1
  | .u64 => 8

/-- A global's type: a scalar, a fixed array of scalars, or an aggregate (a
struct, an array of arrays or of structs) of size bytes, src its type as
tl0 spells it, reached only through addresses (Intr.elem, Intr.field). -/
inductive Ty where
  | scalar (s : Scalar)
  | array (s : Scalar) (n : Nat)
  | agg (src : String) (size : Nat)
  deriving Repr, BEq, DecidableEq, Inhabited

def Ty.size : Ty → Nat
  | .scalar s => s.size
  | .array s n => n * s.size
  | .agg _ n => n

inductive BinOp where
  | add | sub | mul | div | mod
  | band | bor | bxor | shl | shr
  | eq | ne | lt | le | gt | ge
  | land | lor
  deriving Repr, BEq, DecidableEq, Inhabited

/-- Intrinsics of the core (src-tl/tl0c/lex.tl's S_* names). -/
inductive Intr where
  | load8 | load64 | store8 | store64
  | wadd | wsub | wmul | mulhi | sar | slt | neg | bnot | rotl | rotr | bswap
  | adc | sbb | carry
  | arenaAlloc | exit | calldepth | prefetch
  /-- the wide memory forms (gen.tl t0_vop): n, the last argument, a number in 16..256 -/
  | vcopy | vzero | viszero | veq
  | load32 | store32 | store64nt
  | mfence | sfence | fenceSl | pause
  /-- An element's address: base + stride * i (args [base, i]), a bounds trap
  unless i < n. The parser's form of g[i] on an aggregate. -/
  | elem (n stride : Nat)
  /-- A field's address: base + off (args [base]); f names the field. -/
  | field (f : String) (off : Nat)
  /-- An enum's variant e.v (or e.count): the number val. -/
  | variant (e v : String) (val : Nat)
  /-- The cast e(x): x. -/
  | cast (e : String)
  /-- 1, whatever its arguments (numbers): marks a match lowered to its
  if/else chain ("match") and the covered last arm in its else ("arm"). -/
  | mark (kind : String)
  deriving Repr, BEq, DecidableEq, Inhabited

def Intr.arity : Intr → Nat
  | .load8 | .load64 | .neg | .bnot | .bswap | .arenaAlloc | .exit | .prefetch => 1
  | .store8 | .store64 | .wadd | .wsub | .wmul | .mulhi | .sar | .slt | .rotl | .rotr => 2
  | .adc | .sbb => 3
  | .carry | .calldepth => 0
  | .vcopy | .veq => 3
  | .vzero | .viszero | .store32 | .store64nt => 2
  | .load32 => 1
  | .mfence | .sfence | .fenceSl | .pause => 0
  | .elem .. => 2
  | .field .. | .cast _ => 1
  | .variant .. | .mark _ => 0

def Intr.name : Intr → String
  | .load8 => "load8" | .load64 => "load64" | .store8 => "store8" | .store64 => "store64"
  | .wadd => "wadd" | .wsub => "wsub" | .wmul => "wmul" | .mulhi => "mulhi"
  | .sar => "sar" | .slt => "slt" | .neg => "neg" | .bnot => "not"
  | .rotl => "rotl" | .rotr => "rotr" | .bswap => "bswap"
  | .adc => "adc" | .sbb => "sbb" | .carry => "carry"
  | .arenaAlloc => "arena_alloc" | .exit => "exit" | .calldepth => "calldepth"
  | .prefetch => "prefetch"
  | .vcopy => "vcopy" | .vzero => "vzero" | .viszero => "viszero" | .veq => "veq"
  | .load32 => "load32" | .store32 => "store32" | .store64nt => "store64_nt"
  | .mfence => "mfence" | .sfence => "sfence" | .fenceSl => "fence_sl" | .pause => "pause"
  | .elem n k => s!"(elem {n} {k})" | .field f _ => s!"(field {f})"
  | .variant e v _ => s!"{e}.{v}" | .cast e => e | .mark k => s!"(mark {k})"

/-- The intrinsics a program names (the others are the parser's forms). -/
def Intr.all : List Intr :=
  [.load8, .load64, .store8, .store64, .wadd, .wsub, .wmul, .mulhi, .sar, .slt, .neg,
   .bnot, .rotl, .rotr, .bswap, .adc, .sbb, .carry, .arenaAlloc, .exit, .calldepth, .prefetch,
   .vcopy, .vzero, .viszero, .veq, .load32, .store32, .store64nt, .mfence, .sfence, .fenceSl, .pause]

/-- elem, field, variant, cast and mark: the parser's forms, no tl0 name. -/
def Intr.isForm : Intr → Bool
  | .elem .. | .field .. | .variant .. | .cast _ | .mark _ => true
  | _ => false

def Intr.ofName? (s : String) : Option Intr := Intr.all.find? (·.name == s)

inductive Expr where
  /-- a number (consts are folded to numbers by the parser) -/
  | num (v : Word)
  /-- a local, else a global scalar -/
  | var (x : String)
  /-- g[i] of a global array -/
  | index (g : String) (i : Expr)
  | bin (op : BinOp) (a b : Expr)
  /-- !e: 1 when e is 0, else 0 -/
  | lnot (e : Expr)
  | call (f : String) (args : List Expr)
  | intr (i : Intr) (args : List Expr)
  /-- write(fd, buf, off, len): buf names a global [u8; N]; an event -/
  | write (fd : Expr) (buf : String) (off len : Expr)
  /-- bufaddr(g), and a global array named as a call's argument: its address -/
  | addr (g : String)
  deriving Repr, BEq, Inhabited

inductive Stmt where
  /-- let x = e; -/
  | decl (x : String) (e : Expr)
  /-- x = e; for a local, else a global scalar -/
  | assign (x : String) (e : Expr)
  /-- g[i] = e; -/
  | store (g : String) (i e : Expr)
  /-- e; -/
  | expr (e : Expr)
  | ite (c : Expr) (t e : List Stmt)
  /-- while c fuel n { body } -/
  | while (c : Expr) (fuel : Nat) (body : List Stmt)
  | ret (e : Option Expr)
  | brk
  | cont
  deriving Repr, BEq, Inhabited

structure Fn where
  name : String
  params : List String
  body : List Stmt
  deriving Repr, BEq, Inhabited

structure Global where
  name : String
  ty : Ty
  /-- an initialized global's bytes (a string at most its size; the rest 0) -/
  init : Option (List (BitVec 8)) := none
  deriving Repr, BEq, Inhabited

/-- A program: its globals and functions in source order (one file, or several
concatenated: the core has no priv). -/
structure Program where
  globals : List Global
  fns : List Fn
  /-- struct declarations, in order: fields as (name, type as tl0 spells it);
  for printing (the layout is in the globals' types and the field offsets) -/
  structs : List (String × List (String × String)) := []
  /-- enum declarations: variants and their values; for printing -/
  enums : List (String × List (String × Nat)) := []
  deriving Repr, BEq, Inhabited

end Tl0

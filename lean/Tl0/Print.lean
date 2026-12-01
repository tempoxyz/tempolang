/-
  The core AST printed back as tl0 source tl0c compiles: binary operators
  with the fewest parentheses tl0c's precedence climbing (gen.tl's
  gen_binop levels) needs, so the two parsers' precedence is tested too.
  The parser's forms print as the surface tl0 they stand for
  (Tl0/Surface.lean): loads and stores at places as g[i].f, variants as
  E.V, casts as E(x), a lowered match as match.
-/
import Tl0.Syntax
import Tl0.Surface

namespace Tl0.Print
open Tl0.Surface

def BinOp.level : BinOp → Nat
  | .lor => 1 | .land => 2
  | .eq | .ne | .lt | .le | .gt | .ge => 3
  | .bor => 4 | .bxor => 5 | .band => 6 | .shl | .shr => 7
  | .add | .sub => 8 | .mul | .div | .mod => 9

def BinOp.tok : BinOp → String
  | .add => "+" | .sub => "-" | .mul => "*" | .div => "/" | .mod => "%"
  | .band => "&" | .bor => "|" | .bxor => "^" | .shl => "<<" | .shr => ">>"
  | .eq => "==" | .ne => "!=" | .lt => "<" | .le => "<=" | .gt => ">" | .ge => ">="
  | .land => "&&" | .lor => "||"

mutual
/-- e printed where an operand of level at least min is expected. -/
partial def expr (min : Nat) : Expr → String
  | .num v => toString v.toNat
  | .var x => x
  | .index g i => s!"{g}[{expr 1 i}]"
  | .bin op a b =>
    let lv := BinOp.level op
    let s := s!"{expr lv a} {BinOp.tok op} {expr (lv + 1) b}"
    if lv < min then s!"({s})" else s
  | .lnot a => s!"!{expr 10 a}"
  | .call f args => s!"{f}({args_ args})"
  | .intr i args => intr expr i args
  | .write fd b o l => s!"write({expr 1 fd}, {b}, {expr 1 o}, {expr 1 l})"
  | .addr g => s!"bufaddr({g})"

partial def args_ (es : List Expr) : String := ", ".intercalate (es.map (expr 1))

/-- An intrinsic or a parser form, sub-expressions printed by pe. -/
partial def intr (pe : Nat → Expr → String) (i : Intr) (args : List Expr) : String :=
  match i, args with
  | .load8, [a] | .load64, [a] => match placeView a with
    | some (g, steps) => place pe g steps
    | none => s!"{i.name}({pe 1 a})"
  | .variant e v _, _ => s!"{e}.{v}"
  | .cast e, [x] => s!"{e}({pe 1 x})"
  | .mark _, _ => "1"
  | .elem .., _ | .field .., _ => "0"
  | _, _ => s!"{i.name}({", ".intercalate (args.map (pe 1))})"

partial def place (pe : Nat → Expr → String) (g : String) (steps : List Step) : String :=
  g ++ String.join (steps.map fun st => match st with
    | .idx i => s!"[{pe 1 i}]"
    | .fld f => s!".{f}")
end

/-- In a user call's arguments a global array is its name (tl0c passes its address). -/
def callArg : Expr → String
  | .addr g => g
  | e => expr 1 e

def expr' : Expr → String
  | .call f args => s!"{f}({", ".intercalate (args.map callArg)})"
  | e => expr 1 e

partial def ind (n : Nat) : String := String.ofList (List.replicate (4 * n) ' ')

mutual
partial def stmt (d : Nat) (st : Stmt) : String :=
  match matchView st with
  | some (scrut, arms, wild) =>
    s!"{ind d}match {exprTop scrut} " ++ "{\n" ++
      String.join (arms.map fun (vs, b) =>
        s!"{ind (d + 1)}{" | ".intercalate (vs.map exprTop)} => " ++ blk (d + 1) b ++ "\n") ++
      (match wild with
       | some w => s!"{ind (d + 1)}_ => " ++ blk (d + 1) w ++ "\n"
       | none => "") ++ ind d ++ "}\n"
  | none => stmt0 d st

partial def stmt0 (d : Nat) : Stmt → String
  | .expr (.intr i [a, v]) =>
    match i, placeView a with
    | .store8, some (g, steps) | .store64, some (g, steps) =>
      s!"{ind d}{place exprU g steps} = {exprTop v};\n"
    | _, _ => s!"{ind d}{exprTop (.intr i [a, v])};\n"
  | .decl x e => s!"{ind d}let {x} = {exprTop e};\n"
  | .assign x e => s!"{ind d}{x} = {exprTop e};\n"
  | .store g i e => s!"{ind d}{g}[{exprTop i}] = {exprTop e};\n"
  | .expr e => s!"{ind d}{exprTop e};\n"
  | .ite c t f => s!"{ind d}if {exprTop c} " ++ ifTail d t f
  | .while c n b => s!"{ind d}while {exprTop c} fuel {n} " ++ blk d b ++ "\n"
  | .ret none => s!"{ind d}return;\n"
  | .ret (some e) => s!"{ind d}return {exprTop e};\n"
  | .brk => s!"{ind d}break;\n"
  | .cont => s!"{ind d}continue;\n"

partial def ifTail (d : Nat) (t f : List Stmt) : String :=
  match f with
  | [] => blk d t ++ "\n"
  | [.ite c t2 f2] => blk d t ++ s!" else if {exprTop c} " ++ ifTail d t2 f2
  | _ => blk d t ++ " else " ++ blk d f ++ "\n"

partial def blk (d : Nat) (ss : List Stmt) : String :=
  "{\n" ++ String.join (ss.map (stmt (d + 1))) ++ ind d ++ "}"

/-- A user call's arguments print a global array by name, everywhere in e. -/
partial def exprTop (e : Expr) : String := exprU 1 e

partial def exprU (min : Nat) : Expr → String
  | .call f args => s!"{f}({", ".intercalate (args.map fun a => match a with | .addr g => g | a => exprU 1 a)})"
  | .bin op a b =>
    let lv := BinOp.level op
    let s := s!"{exprU lv a} {BinOp.tok op} {exprU (lv + 1) b}"
    if lv < min then s!"({s})" else s
  | .lnot a => s!"!{exprU 10 a}"
  | .index g i => s!"{g}[{exprU 1 i}]"
  | .intr i args => intr exprU i args
  | .write fd b o l => s!"write({exprU 1 fd}, {b}, {exprU 1 o}, {exprU 1 l})"
  | e => expr min e
end

def scalar : Scalar → String
  | .u8 => "u8" | .u64 => "u64"

def ty : Ty → String
  | .scalar s => scalar s
  | .array s n => s!"[{scalar s}; {n}]"
  | .agg src _ => src

/-- A string literal tl0c's lexer reads back as bs. -/
def strLit (bs : List (BitVec 8)) : String :=
  let esc (c : Char) : String :=
    if c == '\n' then "\\n" else if c == '\t' then "\\t" else if c == '\r' then "\\r"
    else if c.toNat == 0 then "\\0" else if c == '\\' then "\\\\" else if c == '"' then "\\\""
    else c.toString
  let chars := match String.fromUTF8? (ByteArray.mk (bs.map fun (b : BitVec 8) => b.toNat.toUInt8).toArray) with
    | some s => s.toList
    | none => bs.map fun (b : BitVec 8) => Char.ofNat b.toNat
  "\"" ++ String.join (chars.map esc) ++ "\""

def global (g : Global) : String :=
  match g.init with
  | some bs => s!"var {g.name}: {ty g.ty} = {strLit bs};\n"
  | none => s!"var {g.name}: {ty g.ty};\n"

def fn (f : Fn) : String :=
  let ps := ", ".intercalate (f.params.map (· ++ ": u64"))
  s!"fn {f.name}({ps}) -> u64 " ++ blk 0 f.body ++ "\n"

def program (p : Program) : String :=
  "@legacy;\n" ++
    String.join (p.structs.map fun (n, fs) =>
      s!"struct {n} " ++ "{ " ++ String.join (fs.map fun (f, t) => s!"{f}: {t}, ") ++ "}\n") ++
    String.join (p.enums.map fun (n, vs) =>
      s!"enum {n} " ++ "{ " ++ String.join (vs.map fun (v, k) => s!"{v} = {k}, ") ++ "}\n") ++
    String.join (p.globals.map global) ++
    String.join (p.fns.map fn)

end Tl0.Print

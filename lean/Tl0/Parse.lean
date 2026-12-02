/-
  A parser for tl0 source in the core subset (Tl0/Syntax.lean), the bridge
  from tl0 text to the Lean AST: the fuzzer gives tl0c and this parser the
  same text. Attributes (@total, @trusted(..), @span(..), @pre(..), ...),
  @legacy; and priv are read and dropped (attributes are checker input, not
  semantics; a @pre that a caller did not prove is a run-time check tl0c
  adds, which the core leaves out: drop @pre from code you run here).
  consts are folded to numbers. Structs, arrays of arrays and of structs,
  initialized globals, enums (variants, E.count, casts) and match are read
  into the core's forms (Tl0/Surface.lean). Anything else outside the core
  is an error that names it.
-/
import Tl0.Semantics
import Tl0.Surface

namespace Tl0.Parse
open Tl0.Surface

inductive Tok where
  | ident (s : String)
  | num (v : Nat)
  | str (s : String)
  | p (s : String)
  | eof
  deriving Repr, BEq, Inhabited

def Tok.show : Tok → String
  | .ident s => s | .num v => toString v | .str s => s!"\"{s}\"" | .p s => s | .eof => "end of input"

def puncts : List String :=
  ["<<", ">>", "<=", ">=", "==", "!=", "&&", "||", "->", "::", "=>",
   "(", ")", "{", "}", "[", "]", ",", ";", ":", "=", "<", ">", "+", "-", "*", "/", "%",
   "&", "|", "^", "!", ".", "@"]

def isIdStart (c : Char) : Bool := c.isAlpha || c == '_'
def isIdChar (c : Char) : Bool := c.isAlphanum || c == '_'

def escChar : Char → Option Nat
  | 'n' => some 10 | 't' => some 9 | 'r' => some 13 | '0' => some 0
  | '\\' => some 92 | '\'' => some 39 | '"' => some 34 | _ => none

partial def lex (s : String) : Except String (Array (Tok × Nat)) := do
  let cs := s.toList.toArray
  let n := cs.size
  let rec go (i line : Nat) (acc : Array (Tok × Nat)) : Except String (Array (Tok × Nat)) := do
    if i ≥ n then return acc.push (.eof, line)
    let c := cs[i]!
    if c == '\n' then go (i + 1) (line + 1) acc
    else if c.isWhitespace || c.toNat == 0x1c then go (i + 1) line acc
    else if c == '/' && i + 1 < n && cs[i+1]! == '/' then
      let mut j := i
      while j < n && cs[j]! != '\n' do j := j + 1
      go j line acc
    else if c == '/' && i + 1 < n && cs[i+1]! == '*' then
      let mut j := i + 2
      let mut l := line
      while j + 1 < n && !(cs[j]! == '*' && cs[j+1]! == '/') do
        if cs[j]! == '\n' then l := l + 1
        j := j + 1
      go (j + 2) l acc
    else if c.isDigit then
      let mut j := i
      let mut v := 0
      if c == '0' && i + 1 < n && (cs[i+1]! == 'x' || cs[i+1]! == 'X') then
        j := i + 2
        while j < n && (cs[j]!.isHexDigit || cs[j]! == '_') do
          let d := cs[j]!
          if d != '_' then
            v := v * 16 + (if d.isDigit then d.toNat - 48 else (d.toLower.toNat - 87))
          j := j + 1
      else
        while j < n && (cs[j]!.isDigit || cs[j]! == '_') do
          if cs[j]! != '_' then v := v * 10 + (cs[j]!.toNat - 48)
          j := j + 1
      go j line (acc.push (.num v, line))
    else if c == '\'' then
      if i + 2 < n && cs[i+1]! == '\\' then
        match escChar cs[i+2]! with
        | some v => if i + 3 < n && cs[i+3]! == '\'' then go (i + 4) line (acc.push (.num v, line))
                    else throw s!"line {line}: bad char literal"
        | none => throw s!"line {line}: bad escape"
      else if i + 2 < n && cs[i+2]! == '\'' then go (i + 3) line (acc.push (.num cs[i+1]!.toNat, line))
      else throw s!"line {line}: bad char literal"
    else if c == '"' then
      -- escapes decoded as tl0c's lexer does (lx_escape)
      let mut j := i + 1
      let mut str := ""
      let mut bad := false
      while j < n && cs[j]! != '"' do
        if cs[j]! == '\\' && j + 1 < n then
          match escChar cs[j+1]! with
          | some v => str := str.push (Char.ofNat v)
          | none => bad := true
          j := j + 2
        else
          str := str.push cs[j]!
          j := j + 1
      if bad then throw s!"line {line}: bad escape"
      go (j + 1) line (acc.push (.str str, line))
    else if isIdStart c then
      let mut j := i
      let mut id := ""
      while j < n && isIdChar cs[j]! do
        id := id.push cs[j]!
        j := j + 1
      go j line (acc.push (.ident id, line))
    else
      let two := if i + 1 < n then String.ofList [c, cs[i+1]!] else ""
      if puncts.contains two then go (i + 2) line (acc.push (.p two, line))
      else if puncts.contains (String.ofList [c]) then go (i + 1) line (acc.push (.p (String.ofList [c]), line))
      else throw s!"line {line}: unexpected character {c}"
  go 0 1 #[]

/-- Parser state: the tokens and the position. -/
structure PS where
  toks : Array (Tok × Nat)
  pos : Nat := 0

abbrev P := StateT PS (Except String)

def peek : P Tok := do let s ← get; return (s.toks[s.pos]?.map (·.1)).getD .eof
def peek2 : P Tok := do let s ← get; return (s.toks[s.pos + 1]?.map (·.1)).getD .eof
def line : P Nat := do let s ← get; return (s.toks[s.pos]?.map (·.2)).getD 0
def adv : P Unit := modify fun s => { s with pos := s.pos + 1 }
def fail {α} (msg : String) : P α := do
  let l ← line
  let t ← peek
  throw s!"line {l}: {msg} (at {t.show})"
def isP (x : String) : P Bool := do return (← peek) == .p x
def isKw (x : String) : P Bool := do return (← peek) == .ident x
def eatP (x : String) : P Bool := do if ← isP x then adv; return true else return false
def eatKw (x : String) : P Bool := do if ← isKw x then adv; return true else return false
def wantP (x : String) : P Unit := do unless ← eatP x do fail s!"expected {x}"
def ident : P String := do
  match ← peek with
  | .ident s => adv; return s
  | _ => fail "expected a name"

def keywords : List String :=
  ["const", "struct", "var", "fn", "let", "if", "else", "while", "fuel", "return", "break",
   "continue", "u64", "u8", "priv", "enum", "match", "unit", "sealed", "session", "for", "loop", "impl", "use"]

def binLevel : String → Option (Nat × BinOp)
  | "||" => some (1, .lor) | "&&" => some (2, .land)
  | "==" => some (3, .eq) | "!=" => some (3, .ne) | "<" => some (3, .lt)
  | "<=" => some (3, .le) | ">" => some (3, .gt) | ">=" => some (3, .ge)
  | "|" => some (4, .bor) | "^" => some (5, .bxor) | "&" => some (6, .band)
  | "<<" => some (7, .shl) | ">>" => some (7, .shr)
  | "+" => some (8, .add) | "-" => some (8, .sub)
  | "*" => some (9, .mul) | "/" => some (9, .div) | "%" => some (9, .mod)
  | _ => none

/-- A type as written: lengths may name consts, names are structs, enums
or units (resolved by the program, rty). -/
inductive PTy where
  | u8
  | u64
  | arr (e : PTy) (n : Sum Nat String)
  | named (n : String)
  deriving Inhabited

partial def ty : P PTy := do
  if ← eatP "[" then
    let e ← ty
    wantP ";"
    let n ← match ← peek with
      | .num v => do adv; pure (Sum.inl v)
      | .ident c => do adv; pure (Sum.inr c)
      | _ => fail "expected an array length"
    wantP "]"
    return .arr e n
  if ← eatKw "u64" then return .u64
  if ← eatKw "u8" then return .u8
  return .named (← ident)

mutual
partial def expr (min : Nat) : P Expr := do
  let mut lhs ← unary
  repeat
    match ← peek with
    | .p o =>
      match binLevel o with
      | some (lv, op) =>
        if lv < min then break
        adv
        let rhs ← expr (lv + 1)
        lhs := .bin op lhs rhs
      | none => break
    | _ => break
  return lhs

/-- Postfix [i] on a name is Expr.index; on anything else, and .f, the
parser forms Intr.elem 0 0 and Intr.field f 0 until rexpr knows the types. -/
partial def unary : P Expr := do
  if ← eatP "!" then return .lnot (← unary)
  let mut e ← primary
  repeat
    if ← isP "[" then
      adv
      let i ← expr 1
      wantP "]"
      match e with
      | .var g => e := .index g i
      | _ => e := .intr (.elem 0 0) [e, i]
    else if ← eatP "." then
      e := .intr (.field (← ident) 0) [e]
    else break
  return e

partial def primary : P Expr := do
  match ← peek with
  | .num v =>
    adv
    if v ≥ 2 ^ 64 then fail "number does not fit in u64"
    return .num (BitVec.ofNat 64 v)
  | .p "(" => adv; let e ← expr 1; wantP ")"; return e
  | .ident n =>
    if keywords.contains n then fail s!"keyword {n} in an expression"
    adv
    if ← eatP "(" then
      let mut args := #[]
      unless ← eatP ")" do
        repeat
          args := args.push (← expr 1)
          if ← eatP ")" then break
          wantP ","
      return .call n args.toList
    return .var n
  | _ => fail "expected an expression"
end

mutual
partial def block : P (List Stmt) := do
  wantP "{"
  let mut ss := #[]
  while !(← eatP "}") do
    if (← peek) == .eof then fail "unclosed block"
    ss := ss.push (← stmt)
  return ss.toList

partial def ifRest : P Stmt := do
  let c ← expr 1
  let t ← block
  if ← eatKw "else" then
    if ← eatKw "if" then return .ite c t [← ifRest]
    return .ite c t (← block)
  return .ite c t []

partial def stmt : P Stmt := do
  if ← eatKw "let" then
    let x ← ident
    if ← eatP ":" then let _ ← ty
    wantP "="
    let e ← expr 1
    wantP ";"
    return .decl x e
  if ← eatKw "if" then return ← ifRest
  if ← eatKw "while" then
    let c ← expr 1
    unless ← eatKw "fuel" do fail "expected fuel"
    let n ← match ← peek with
      | .num v => do adv; pure (Sum.inl v)
      | .ident c => do adv; pure (Sum.inr c)
      | _ => fail "expected the fuel"
    let body ← block
    match n with
    | .inl v => return .while c v body
    | .inr k => return .while (.call "__fuel" [.var k, c]) 0 body
  if ← eatKw "return" then
    if ← eatP ";" then return .ret none
    let e ← expr 1
    wantP ";"
    return .ret (some e)
  if ← eatKw "break" then wantP ";"; return .brk
  if ← eatKw "continue" then wantP ";"; return .cont
  if ← eatKw "match" then
    -- enum.tl's rewrite: a hidden let, then the if/else chain (Surface.matchStmt)
    let m := s!"$match{(← get).pos}"
    let scrut ← expr 1
    wantP "{"
    let mut arms : Array (List Expr × List Stmt) := #[]
    let mut wild : Option (List Stmt) := none
    while !(← eatP "}") do
      if (← peek) == .eof then fail "unclosed match"
      if ← eatKw "_" then
        wantP "=>"
        wild := some (← block)
      else
        let mut vs := #[← unary]
        while ← eatP "|" do vs := vs.push (← unary)
        wantP "=>"
        arms := arms.push (vs.toList, ← block)
      let _ ← eatP ","
    if arms.isEmpty then fail "a match without variant arms"
    return matchStmt m scrut arms.toList wild
  for kw in ["for", "loop"] do
    if ← isKw kw then fail s!"{kw} is outside the core"
  let lhs ← expr 1
  if ← eatP "=" then
    let rhs ← expr 1
    wantP ";"
    match lhs with
    | .var x => return .assign x rhs
    | .index g i => return .store g i rhs
    | .intr (.elem ..) _ | .intr (.field ..) _ => return .expr (.intr (.mark "assign") [lhs, rhs])
    | _ => fail "assignment to something other than a name or a place"
  wantP ";"
  return .expr lhs
end

partial def skipParens : P Unit := do
  let mut depth := 0
  repeat
    match ← peek with
    | .p "(" => depth := depth + 1; adv
    | .p ")" => depth := depth - 1; adv; if depth == 0 then break
    | .eof => fail "unclosed attribute"
    | _ => adv

/-- Skip attributes; true for a file's @legacy; marker (consumed). -/
partial def attrs : P Unit := do
  while ← isP "@" do
    adv
    let _ ← ident
    if ← isP "(" then skipParens
    let _ ← eatP ";"

inductive Item where
  | const (name : String) (e : Expr)
  | var (name : String) (t : PTy) (init : Option String)
  | fn (f : Fn)
  | struct (name : String) (fields : List (String × PTy))
  | enum (name : String) (variants : List (String × Option Expr))

partial def item : P Item := do
  attrs
  let _ ← eatKw "priv"
  attrs
  if ← eatKw "const" then
    let n ← ident
    wantP "="
    let e ← expr 1
    wantP ";"
    return .const n e
  if ← eatKw "var" then
    let n ← ident
    wantP ":"
    let t ← ty
    let mut init := none
    if ← eatP "=" then
      match ← peek with
      | .str s => adv; init := some s
      | _ => fail "an initializer must be a string"
    wantP ";"
    return .var n t init
  if ← eatKw "struct" then
    let n ← ident
    wantP "{"
    let mut fs := #[]
    while !(← eatP "}") do
      let f ← ident
      wantP ":"
      fs := fs.push (f, ← ty)
      unless ← eatP "," do
        wantP "}"
        break
    return .struct n fs.toList
  if ← eatKw "enum" then
    let n ← ident
    wantP "{"
    let mut vs := #[]
    while !(← eatP "}") do
      let v ← ident
      let mut e := none
      if ← eatP "=" then e := some (← expr 1)
      if let .str _ := ← peek then fail "enum variant names are outside the core"
      vs := vs.push (v, e)
      unless ← eatP "," do
        wantP "}"
        break
    return .enum n vs.toList
  if ← eatKw "fn" then
    let n ← ident
    wantP "("
    let mut ps := #[]
    unless ← eatP ")" do
      repeat
        ps := ps.push (← ident)
        wantP ":"
        let _ ← ty
        if ← eatP ")" then break
        wantP ","
    if ← eatP "->" then
      unless ← eatP "!" do let _ ← ty
    let body ← block
    return .fn { name := n, params := ps.toList, body }
  fail "expected const, var, struct, enum or fn (units, sessions are outside the core)"

partial def items : P (Array Item) := do
  let mut acc := #[]
  repeat
    attrs
    if (← peek) == .eof then break
    acc := acc.push (← item)
  return acc

/-- Constant folding as tl0c's P::eval: a const that would trap is an error. -/
partial def cval (cs : List (String × Nat)) : Expr → Except String Nat
  | .num v => pure v.toNat
  | .var x => match cs.lookup x with
    | some v => pure v
    | none => throw s!"{x} is not a const"
  | .bin op a b => do
    let x ← cval cs a
    let y ← cval cs b
    let m := 2 ^ 64
    match op with
    | .add => if x + y < m then pure (x + y) else throw "const overflow"
    | .sub => if y ≤ x then pure (x - y) else throw "const underflow"
    | .mul => if x * y < m then pure (x * y) else throw "const overflow"
    | .div => if y = 0 then throw "const division by zero" else pure (x / y)
    | .mod => if y = 0 then throw "const division by zero" else pure (x % y)
    | .band => pure (x &&& y) | .bor => pure (x ||| y) | .bxor => pure (x ^^^ y)
    | .shl => if y ≤ 63 then pure ((x <<< y) % m) else throw "const shift"
    | .shr => if y ≤ 63 then pure (x >>> y) else throw "const shift"
    | _ => throw "comparison in a const"
  | _ => throw "not a constant expression"

structure Ctx where
  consts : List (String × Nat)
  globals : List Global
  fns : List String
  structs : Structs := []
  enums : List (String × List (String × Nat)) := []
  /-- each global's surface type -/
  gtys : List (String × STy) := []

def Ctx.isArray (c : Ctx) (x : String) : Bool :=
  c.globals.any fun g => g.name == x && match g.ty with | .array .. | .agg .. => true | _ => false

def Ctx.isU8Array (c : Ctx) (x : String) : Bool :=
  c.globals.any fun g => g.name == x && g.ty == .array .u8 (match g.ty with | .array _ n => n | _ => 0)

/-- g names a global [u8; N] or [u64; N] (Expr.index's arrays). -/
def Ctx.isFlat (c : Ctx) (x : String) : Bool :=
  c.globals.any fun g => g.name == x && match g.ty with | .array .. => true | _ => false

def Ctx.isEnum (c : Ctx) (x : String) : Bool := (c.enums.lookup x).isSome

def Ctx.variant? (c : Ctx) (e v : String) : Option Nat := do
  let vs ← c.enums.lookup e
  if v == "count" then return vs.length
  vs.lookup v

/-- The resolved type of a written one. -/
partial def rty (consts : List (String × Nat)) (ss : Structs) : PTy → Except String STy
  | .u8 => pure .u8
  | .u64 => pure .u64
  | .arr e n => do
    let e ← rty consts ss e
    match n with
    | .inl k => pure (.arr e k)
    | .inr k => match consts.lookup k with
      | some v => pure (.arr e v)
      | none => throw s!"array length {k} is not an earlier const"
  | .named n => if (ss.lookup n).isSome then pure (.st n) else pure .u64

mutual
partial def rexpr (c : Ctx) : Expr → Except String Expr
  | .num v => pure (.num v)
  | .var x => match c.consts.lookup x with
    | some v => pure (.num (BitVec.ofNat 64 v))
    | none => pure (.var x)
  | .index g i => do
    if c.isFlat g || !(c.gtys.lookup g).isSome then return .index g (← rexpr c i)
    loadPlace c (.index g i)
  | .intr (.field v _) [.var e] =>
    if c.isEnum e then
      match c.variant? e v with
      | some n => pure (.intr (.variant e v n) [])
      | none => throw s!"{e} has no variant {v}"
    else loadPlace c (.intr (.field v 0) [.var e])
  | .intr (.elem n k) args => loadPlace c (.intr (.elem n k) args)
  | .intr (.field f o) args => loadPlace c (.intr (.field f o) args)
  | .bin op a b => do pure (.bin op (← rexpr c a) (← rexpr c b))
  | .lnot a => do pure (.lnot (← rexpr c a))
  | .call f args => do
    if c.fns.contains f then
      let args ← args.mapM fun a => match a with
        | .var x => if c.isArray x && !(c.consts.lookup x).isSome then pure (.addr x) else rexpr c a
        | _ => rexpr c a
      return .call f args
    if c.isEnum f then
      match args with
      | [x] => return .intr (.cast f) [← rexpr c x]
      | _ => throw s!"the cast {f}(x) takes one value"
    if f == "write" then
      match args with
      | [fd, .var b, o, l] =>
        if c.isU8Array b then return .write (← rexpr c fd) b (← rexpr c o) (← rexpr c l)
        else throw s!"write: {b} is no global [u8; N]"
      | _ => throw "write takes (fd, buf, off, len)"
    if f == "bufaddr" then
      match args with
      | [.var b] => if c.isArray b then return .addr b else throw s!"bufaddr: {b} is no global array or struct"
      | _ => throw "bufaddr takes one buffer"
    match Intr.ofName? f with
    | some i =>
      if args.length ≠ i.arity then throw s!"{f} takes {i.arity} arguments"
      let args ← args.mapM (rexpr c)
      if [Intr.vcopy, .vzero, .viszero, .veq].contains i then
        match args.getLast? with
        | some (.num n) => if n.toNat < 16 ∨ n.toNat > 256 then throw s!"{f}: n outside 16..256"
        | _ => throw s!"{f}: n must be a number or const"
      return .intr i args
    | none => throw s!"{f}: no such function in the core"
  | .intr i args => do pure (.intr i (← args.mapM (rexpr c)))
  | .write fd b o l => do pure (.write (← rexpr c fd) b (← rexpr c o) (← rexpr c l))
  | .addr g => pure (.addr g)

/-- A place's address and type: a global, then [i] and .f steps. -/
partial def place (c : Ctx) : Expr → Except String (Expr × STy)
  | .var g => match c.gtys.lookup g with
    | some t => pure (.addr g, t)
    | none => throw s!"{g}: no global"
  | .index g i => do placeStep c (← place c (.var g)) (.idx (← rexpr c i))
  | .intr (.elem _ _) [b, i] => do
    let b ← place c b
    placeStep c b (.idx (← rexpr c i))
  | .intr (.field f _) [b] => do placeStep c (← place c b) (.fld f)
  | _ => throw "not a place"

partial def placeStep (c : Ctx) (b : Expr × STy) (st : Step) : Except String (Expr × STy) :=
  match st, b.2 with
  | .idx i, .arr e n => pure (.intr (.elem n (e.size c.structs)) [b.1, i], e)
  | .fld f, .st s => match field? c.structs s f with
    | some (o, ft) => pure (.intr (.field f o) [b.1], ft)
    | none => throw s!"{s} has no field {f}"
  | _, t => throw s!"no such step on a {t.show}"

partial def loadPlace (c : Ctx) (e : Expr) : Except String Expr := do
  let (a, t) ← place c e
  if isScalar t then return load a t
  throw s!"a {t.show} is no value"

partial def rstmt (c : Ctx) : Stmt → Except String Stmt
  | .decl x e => do
    if (c.consts.lookup x).isSome then throw s!"let {x} shadows a const (error 117)"
    pure (.decl x (← rexpr c e))
  | .assign x e => do pure (.assign x (← rexpr c e))
  | .store g i e => do
    if c.isFlat g || !(c.gtys.lookup g).isSome then return .store g (← rexpr c i) (← rexpr c e)
    storePlace c (.index g i) e
  | .expr (.intr (.mark "assign") [lhs, rhs]) => storePlace c lhs rhs
  | .expr e => do pure (.expr (← rexpr c e))
  | .ite cnd t f => do pure (.ite (← rexpr c cnd) (← t.mapM (rstmt c)) (← f.mapM (rstmt c)))
  | .while (.call "__fuel" [.var k, cnd]) 0 body => do
    match c.consts.lookup k with
    | some v => pure (.while (← rexpr c cnd) v (← body.mapM (rstmt c)))
    | none => throw s!"fuel {k} is not a const"
  | .while cnd n body => do pure (.while (← rexpr c cnd) n (← body.mapM (rstmt c)))
  | .ret none => pure (.ret none)
  | .ret (some e) => do pure (.ret (some (← rexpr c e)))
  | .brk => pure .brk
  | .cont => pure .cont

/-- place = v: the place's address runs first (its bounds checks), then v. -/
partial def storePlace (c : Ctx) (lhs rhs : Expr) : Except String Stmt := do
  let (a, t) ← place c lhs
  unless isScalar t do throw s!"assigning a {t.show}"
  return store a t (← rexpr c rhs)
end

/-- A string initializer's bytes (UTF-8, as the source file holds it). -/
def strBytes (s : String) : List (BitVec 8) := s.toUTF8.toList.map fun b => BitVec.ofNat 8 b.toNat

/-- Consts, structs, enums and globals of the items, in order. -/
def decls (its : Array Item) (lenient : Bool := false) : Except String Ctx := do
  let mut consts : List (String × Nat) := []
  let mut globals : Array Global := #[]
  let mut gtys : List (String × STy) := []
  let mut ss : Structs := []
  let mut enums : List (String × List (String × Nat)) := []
  for it in its do
    match it with
    | .const n e =>
      match cval consts e with
      | .ok v => consts := consts ++ [(n, v)]
      | .error m => if !lenient then throw m
    | .struct n fs =>
      match fs.mapM fun (f, t) => do pure (f, ← rty consts ss t) with
      | .ok fs => ss := ss ++ [(n, fs)]
      | .error m => if !lenient then throw m
    | .enum n vs =>
      let mut nxt := 0
      let mut acc := #[]
      for (v, e) in vs do
        let val ← match e with
          | some e => cval consts e
          | none => pure nxt
        acc := acc.push (v, val)
        nxt := val + 1
      enums := enums ++ [(n, acc.toList)]
    | .var n t init =>
      match rty consts ss t with
      | .ok st =>
        let ct := coreTy ss st
        let bs := init.map strBytes
        if (bs.map (·.length)).getD 0 > ct.size then
          if !lenient then throw s!"{n}: initializer longer than the global (error 26)"
        else
          globals := globals.push { name := n, ty := ct, init := bs }
          gtys := gtys ++ [(n, st)]
      | .error m => if !lenient then throw m
    | .fn _ => pure ()
  let fns := its.toList.filterMap fun it => match it with | .fn f => some f.name | _ => none
  return { consts, globals := globals.toList, fns, structs := ss, enums, gtys }

def program (src : String) : Except String Program := do
  let toks ← lex src
  let (its, _) ← items.run { toks }
  let ctx ← decls its
  let fns := its.toList.filterMap fun it => match it with | .fn f => some f | _ => none
  let fns' ← fns.mapM fun f => do
    for p in f.params do
      if (ctx.consts.lookup p).isSome then throw s!"parameter {p} of {f.name} shadows a const (error 117)"
    pure { f with body := ← f.body.mapM (rstmt ctx) }
  return { globals := ctx.globals, fns := fns',
           structs := ctx.structs.map fun (n, fs) => (n, fs.map fun (f, t) => (f, t.show)),
           enums := ctx.enums }

end Tl0.Parse

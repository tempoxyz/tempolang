/-
  The parser bridge: a tl-ledger spec's source (examples/*.tl) to its
  Ledger.Spec, mechanically. It follows src-tl/parse.tl's grammar for what
  decides an op's run (states and externs in one numbering, consts, ops'
  parameters and bodies, invariants) and skips what does not (guards, node
  bindings, labels). Between an op's parameters and its body it reads the
  ensures and modifies clauses into OpClauses (clauses; Ledger/Clause.lean
  gives them their meaning) and skips the others (completes, reverts, facts);
  an ensures it cannot state (read(..)) is kept as text among the skipped.
  It reads plain tl-ledger; a spec in the Rust-style sugar is read through
  tlc desugar first (lex.tl's dsl_run, what every tlc command reads).

  The differential fuzzer (Ledger/Fuzz.lean, scripts/ledger-diff.sh) runs
  the AST this builds against tlc run (interp.tl over parse.tl's AST), so
  the bridge is checked with the semantics: an op parsed differently runs
  differently.
-/
import Ledger.Syntax
import Ledger.Clause

namespace Ledger.Parse

inductive Tok where
  | id (s : String)
  | num (v : Nat)
  | p (s : String)
  | eof
  deriving Repr, Inhabited, BEq, DecidableEq

def isAlpha (c : Char) : Bool := c.isAlpha || c == '_'
def isWord (c : Char) : Bool := c.isAlphanum || c == '_'

/-- A number token's value (parse.tl parse_lit: 0x, 0o, 0b prefixes, _ skipped). -/
def parseNum (s : String) : Option Nat :=
  let cs := s.toList.filter (· != '_')
  let (radix, ds) := match cs with
    | '0' :: 'x' :: r => (16, r) | '0' :: 'X' :: r => (16, r)
    | '0' :: 'o' :: r => (8, r) | '0' :: 'b' :: r => (2, r)
    | r => (10, r)
  if ds.isEmpty then none else
  ds.foldl (fun acc c => acc.bind fun a =>
    let v := if c.isDigit then c.toNat - '0'.toNat
      else if 'a' ≤ c && c ≤ 'z' then c.toNat - 'a'.toNat + 10
      else if 'A' ≤ c && c ≤ 'Z' then c.toNat - 'A'.toNat + 10 else 99
    if v < radix then some (a * radix + v) else none) (some 0)

def twoChar : List String := ["+=", "-=", "==", "!=", "<=", ">=", "&&"]
def oneChar : List Char := ['(', ')', '{', '}', '[', ']', ':', ';', ',', '=', '+', '-', '<', '>', '!', '*', '/']

partial def lexAux (cs : List Char) (acc : Array Tok) : Except String (Array Tok) :=
  match cs with
  | [] => .ok (acc.push .eof)
  | c :: rest =>
    if c == ' ' || c == '\n' || c == '\t' || c == '\r' then lexAux rest acc
    else if c == '/' && rest.head? == some '/' then lexAux (rest.dropWhile (· != '\n')) acc
    else if isAlpha c then
      let w := cs.takeWhile isWord
      lexAux (cs.drop w.length) (acc.push (.id (String.ofList w)))
    else if c.isDigit then
      let w := cs.takeWhile isWord
      match parseNum (String.ofList w) with
      | some v => lexAux (cs.drop w.length) (acc.push (.num v))
      | none => .error s!"bad number {String.ofList w}"
    else
      let two := String.ofList (cs.take 2)
      if twoChar.contains two then lexAux (cs.drop 2) (acc.push (.p two))
      else if oneChar.contains c then lexAux rest (acc.push (.p (String.singleton c)))
      else .error s!"unknown character {c}"

def lex (s : String) : Except String (Array Tok) := lexAux s.toList #[]

structure SDecl where
  d : StateDecl
  opq : Bool
  deriving Inhabited

structure PParam where
  name : String
  ty : Nat
  role : Nat
  /-- found by name (a value parameter, or a loop's element inside its loop) -/
  vis : Bool
  deriving Inhabited

structure PLocal where
  name : String
  idx : Nat
  /-- 0 visible, 1 hidden for good (declared in a loop), 2 hidden in a loop -/
  hid : Nat
  deriving Inhabited

structure PState where
  toks : Array Tok
  pos : Nat := 0
  states : Array SDecl := #[]
  consts : Array (String × Nat) := #[]
  ops : Array Op := #[]
  invs : Array Inv := #[]
  params : Array PParam := #[]
  locals : Array PLocal := #[]
  nlets : Nat := 0
  inOp : Bool := false
  /-- an invariant's bound variables -/
  bvars : List String := []
  /-- the invariant read old(..): a step invariant -/
  usedOld : Bool := false
  /-- reading a clause: cells inside old(..) are marked (state + OLD) -/
  clause : Bool := false
  inOld : Bool := false
  /-- the current op's clauses, and every op's -/
  ens : Array Ens := #[]
  skipped : Array String := #[]
  mods : Option (List ModCell) := none
  opcl : Array OpClauses := #[]
  deriving Inhabited

abbrev P := StateT PState (Except String)

def peekN (n : Nat) : P Tok := do
  let s ← get
  return s.toks.getD (s.pos + n) .eof

def peek : P Tok := peekN 0

def advance : P Unit := modify fun s => { s with pos := s.pos + 1 }

def next : P Tok := do let t ← peek; advance; return t

def fail {α} (m : String) : P α := do
  let s ← get
  throw s!"{m} at token {s.pos}: {repr (s.toks.getD s.pos .eof)}"

def expectP (p : String) : P Unit := do
  match ← next with
  | .p q => if q == p then return () else fail s!"expected {p}"
  | _ => fail s!"expected {p}"

def expectId : P String := do
  match ← next with
  | .id s => return s
  | _ => fail "expected an identifier"

def expectWord (w : String) : P Unit := do
  match ← next with
  | .id s => if s == w then return () else fail s!"expected {w}"
  | _ => fail s!"expected {w}"

def isP (t : Tok) (p : String) : Bool := t == .p p
def isId (t : Tok) (w : String) : Bool := t == .id w

def findState (n : String) : P (Option Nat) := do
  return (← get).states.findIdx? (·.d.name == n)

def findConst (n : String) : P (Option Nat) := do
  return ((← get).consts.find? (·.1 == n)).map (·.2)

def findParam (n : String) : P (Option Nat) := do
  let s ← get
  if !s.inOp then return none
  return s.params.findIdx? fun p => p.vis && p.name == n

def findArr (n : String) : P (Option Nat) := do
  let s ← get
  return s.params.findIdx? fun p => p.role == 1 && p.name == n

def findLocal (n : String) : P (Option Nat) := do
  let s ← get
  if !s.inOp then return none
  return (s.locals.find? fun l => l.hid == 0 && l.name == n).map (·.idx)

/-- Skip to the token after the next ';' at bracket depth 0. -/
partial def skipStmt : P Unit := do
  let rec go (d : Int) : P Unit := do
    match ← next with
    | .eof => return ()
    | .p ";" => if d == 0 then return () else go d
    | .p "(" | .p "[" | .p "{" => go (d + 1)
    | .p ")" | .p "]" | .p "}" => go (d - 1)
    | _ => go d
  go 0

def keyTy : P Unit := do
  expectP "["; let _ ← expectId; expectP "]"

/-- An optional secret(ZONE) label. -/
def label : P Unit := do
  if isId (← peek) "secret" && isP (← peekN 1) "(" then
    advance; advance; let _ ← expectId; expectP ")"

def stateDecl : P Unit := do
  let kw ← expectId
  let name ← expectId
  expectP ":"
  let mut kind := 0
  if isId (← peek) "map" then
    advance; keyTy; kind := 1
    if isP (← peek) "[" then keyTy; kind := 2
  let vt ← expectId
  label
  expectP ";"
  let d : StateDecl := { name, kind, ext := kw == "extern", isBool := vt == "bool", u128 := vt == "u128" }
  modify fun s => { s with states := s.states.push ⟨d, vt == "bytes32" || vt == "address"⟩ }

def constDecl : P Unit := do
  expectWord "const"
  let name ← expectId
  expectP ":"; let _ ← expectId; expectP "="
  match ← next with
  | .num v => expectP ";"; modify fun s => { s with consts := s.consts.push (name, v) }
  | _ => fail "const value"

/-- A state index as a clause reads it: shifted by OLD inside old(..). -/
def shiftSt (st : Nat) : P Nat := do
  let s ← get
  return if s.clause && s.inOld then st + OLD else st

mutual
partial def key : P Expr := do
  expectP "["
  let n ← expectId
  let k ← if isP (← peek) "[" then cellRef n
    else if (← get).bvars.head? == some n then pure Expr.bound
    else if ((← get).bvars.drop 1).head? == some n then pure Expr.bound2
    else match ← findParam n with
      | some i => pure (Expr.arg i)
      | none => match ← findConst n with
        | some v => pure (Expr.lit v)
        | none => match ← findState n with
          | some st => pure (Expr.cell (← shiftSt st) (.lit 0) (.lit 0))
          | none => fail s!"unknown key {n}"
  expectP "]"
  return k

/-- name's cell: a scalar's, or a map's with its keys (at its '['). -/
partial def cellRef (n : String) : P Expr := do
  let some st ← findState n | fail s!"unknown state {n}"
  let sd := (← get).states[st]!
  let st' ← shiftSt st
  if sd.d.kind == 0 then return .cell st' (.lit 0) (.lit 0)
  let k0 ← key
  let k1 ← if sd.d.kind == 2 then key else pure (.lit 0)
  return .cell st' k0 k1

partial def term : P Expr := do
  match ← peek with
  | .num v => advance; return .lit v
  | .p "(" => advance; let e ← expr; expectP ")"; return e
  | .id n =>
    if n == "old" && isP (← peekN 1) "(" then
      advance; advance
      let o := (← get).inOld
      modify fun s => { s with usedOld := true, inOld := true }
      let e ← expr; expectP ")"
      modify fun s => { s with inOld := o }
      return e
    if n == "declassify" && isP (← peekN 1) "(" then
      advance; advance; let e ← expr; expectP ")"; return e
    if n == "sum" && isP (← peekN 1) "(" && !(← get).inOp then
      advance; advance
      let m ← expectId
      let some st ← findState m | fail s!"unknown state {m}"
      if isP (← peek) "[" then
        let k ← key; expectP ")"; return .ksum st k
      expectP ")"; return .sum st
    advance
    if n == "max_u256" then return .lit (W256 - 1)
    if n == "max_u128" then return .lit (W128 - 1)
    if let some i ← findLocal n then return .loc i
    if let some i ← findParam n then return .arg i
    if let some v ← findConst n then return .lit v
    if (← findState n).isSome then return ← cellRef n
    fail s!"unknown name {n}"
  | _ => fail "expected a term"

partial def factor : P Expr := do
  let mut l ← term
  repeat
    let t ← peek
    if isP t "*" then advance; let r ← term; l := .mul l r
    else if isP t "/" then advance; let r ← term; l := .div l r
    else break
  return l

partial def expr : P Expr := do
  let mut l ← factor
  repeat
    let t ← peek
    if isP t "+" then advance; let r ← factor; l := .add l r
    else if isP t "-" then advance; let r ← factor; l := .sub l r
    else break
  return l
end

def boolState (t : Tok) : P (Option Nat) := do
  match t with
  | .id n =>
    if (← findParam n).isSome || (← findLocal n).isSome || (← findConst n).isSome then return none
    match ← findState n with
    | some st => if (← get).states[st]!.d.isBool then return some st else return none
    | none => return none
  | _ => return none

def cmpOf : Tok → Option Cmp
  | .p "<=" => some .le | .p "<" => some .lt | .p ">=" => some .ge
  | .p ">" => some .gt | .p "==" => some .eq | .p "!=" => some .ne
  | _ => none

def atom : P Atom := do
  let neg := isP (← peek) "!"
  let bt ← if neg then peekN 1 else peek
  -- old(flag) of a bool state
  if isId bt "old" then
    if let .id n ← (if neg then peekN 3 else peekN 2) then
      if let some st ← findState n then
        if (← get).states[st]!.d.isBool then
          if neg then advance
          advance; advance; advance
          let o := (← get).inOld
          modify fun s => { s with usedOld := true, inOld := true }
          let c ← cellRef n
          modify fun s => { s with inOld := o }
          expectP ")"
          return ⟨.eq, c, .lit (if neg then 0 else 1)⟩
  if let some _ ← boolState bt then
    if neg then advance
    let .id n ← next | fail "bool state"
    let c ← cellRef n
    return ⟨.eq, c, .lit (if neg then 0 else 1)⟩
  if neg then fail "! before a non-bool"
  let l ← expr
  let some op := cmpOf (← peek) | fail "expected a comparison"
  advance
  let r ← expr
  return ⟨op, l, r⟩

def cond : P (List Atom) := do
  let mut as : Array Atom := #[]
  repeat
    as := as.push (← atom)
    if isP (← peek) "&&" then advance else break
  return as.toList

def setHid (f : PLocal → PLocal) : P Unit :=
  modify fun s => { s with locals := s.locals.map f }

mutual
partial def block : P (List Stmt) := do
  expectP "{"
  let mut ss : Array Stmt := #[]
  while !isP (← peek) "}" do
    if (← peek) == .eof then fail "unterminated block"
    ss := ss.push (← stmt)
  advance
  return ss.toList

/-- A for or walk body: earlier locals hidden in it, its own hidden after. -/
partial def loopBody : P (List Stmt) := do
  let nl0 := (← get).locals.size
  setHid fun l => if l.hid == 0 then { l with hid := 2 } else l
  let body ← block
  modify fun s => { s with locals := s.locals.mapIdx fun i l =>
    if i < nl0 then (if l.hid == 2 then { l with hid := 0 } else l) else { l with hid := 1 } }
  return body

partial def stmt : P Stmt := do
  let t ← peek
  if isId t "require" then
    advance
    let c ← cond
    expectWord "else"
    let n ← expectId
    expectP ";"
    return .require c n
  if isId t "let" then
    advance
    let n ← expectId
    expectP "="
    let e ← expr
    expectP ";"
    let s ← get
    let i := s.nlets
    set { s with locals := s.locals.push ⟨n, i, 0⟩, nlets := i + 1 }
    return .letL i e
  if isId t "for" then
    if let .id _ ← peekN 1 then
      if isId (← peekN 2) "in" then
        advance
        let en ← expectId
        advance
        let an ← expectId
        let some ap ← findArr an | fail s!"unknown array {an}"
        let s ← get
        let ep := s.params.size
        let ty := s.params[ap]!.ty
        set { s with params := s.params.push ⟨en, ty, 2, true⟩ }
        let body ← loopBody
        modify fun s => { s with params := s.params.set! ep ⟨en, ty, 2, false⟩ }
        return .forIn ep ap body
  if isId t "walk" then
    if let .id _ ← peekN 1 then
      if isId (← peekN 2) "from" then
        advance
        let vn ← expectId
        advance
        let h ← expr
        expectWord "next"
        let nn ← expectId
        let some ns ← findState nn | fail s!"unknown state {nn}"
        let nsc := (← get).states[ns]!.d.kind == 0
        let s ← get
        let ep := s.params.size
        set { s with params := s.params.push ⟨vn, 4, 2, true⟩ }
        let body ← loopBody
        modify fun s => { s with params := s.params.set! ep ⟨vn, 4, 2, false⟩ }
        return .walk ep h ns nsc body
  if isId t "if" then
    advance
    let c ← cond
    let th ← block
    let el ← if isId (← peek) "else" then do
        advance
        if isId (← peek) "if" then pure [← stmt] else block
      else pure []
    return .ite c th el
  -- assignment
  let n ← expectId
  let some st ← findState n | fail s!"assignment to {n}"
  let sd := (← get).states[st]!
  let (k0, k1) ← if sd.d.kind == 0 then pure (Expr.lit 0, Expr.lit 0) else do
    match ← cellRef n with
    | .cell _ a b => pure (a, b)
    | _ => fail "cell"
  let aop ← match ← next with
    | .p "=" => pure AOp.set | .p "+=" => pure AOp.add | .p "-=" => pure AOp.sub
    | _ => fail "expected = += -="
  let e ← if sd.d.isBool then do
      match ← next with
      | .id "true" => pure (Expr.lit 1)
      | .id "false" => pure (Expr.lit 0)
      | _ => fail "bool value"
    else expr
  expectP ";"
  return .assign st k0 k1 aop e
end

def paramDecl : P Unit := do
  let name ← expectId
  expectP ":"
  let mut lst := false
  if isId (← peek) "list" && isP (← peekN 1) "[" then advance; advance; lst := true
  let tt ← expectId
  let ty := match tt with
    | "address" => 0 | "u256" => 1 | "u64" => 2 | "bytes32" => 3 | "u128" => 4 | _ => 99
  if ty == 99 then fail s!"parameter type {tt}"
  let mut role := 0
  if lst then
    expectP ";"; expectP "<="; let _ ← next; expectP "]"; role := 1
  else if isP (← peek) "[" then
    advance; let _ ← next; expectP "]"; role := 1
  label
  modify fun s => { s with params := s.params.push ⟨name, ty, role, role == 0⟩ }

/-- From an op's ')' to its body's '{': clauses, a facts block skipped whole. -/
partial def skipClauses : P Unit := do
  let rec go (d : Int) : P Unit := do
    let t ← peek
    if t == .eof then fail "no op body"
    if d == 0 && isP t "{" then return ()
    if isId t "facts" && isP (← peekN 1) "{" then
      advance; advance
      let rec skipB (e : Nat) : P Unit := do
        match ← next with
        | .eof => fail "unterminated facts"
        | .p "{" => skipB (e + 1)
        | .p "}" => if e == 0 then return () else skipB (e - 1)
        | _ => skipB e
      skipB 0
      go d
    else
      advance
      if isP t "(" || isP t "[" then go (d + 1)
      else if isP t ")" || isP t "]" then go (d - 1)
      else go d
  go 0

def tokText : Tok → String
  | .id s => s
  | .num v => toString v
  | .p s => s
  | .eof => ""

/-- Where a clause ends: the next clause, a facts block or the body. -/
def isClauseEnd (t : Tok) : Bool :=
  t == .eof || isP t "{" || isId t "ensures" || isId t "modifies" || isId t "completes" ||
    isId t "reverts" || isId t "facts"

/-- x's result, or none (and the state as it was) when x fails. -/
def attempt {α : Type} (x : P α) : P (Option α) := fun s =>
  match x s with
  | .ok (a, s') => .ok (some a, s')
  | .error _ => .ok (none, s)

/-- Skip to the clause's end; its tokens as text, and whether it says read(. -/
def skipToEnd : P (String × Bool) := do
  let mut ws : Array String := #[]
  let mut d : Int := 0
  let mut rd := false
  repeat
    let t ← peek
    if d == 0 && isClauseEnd t then break
    if isP t "(" || isP t "[" then d := d + 1
    if isP t ")" || isP t "]" then d := d - 1
    if isId t "read" && isP (← peekN 1) "(" then rd := true
    ws := ws.push (tokText t)
    advance
  let glue (acc : String) (w : String) : String :=
    if acc.isEmpty then w
    else if ["[", "]", ")", ",", ";"].contains w || acc.endsWith "[" || acc.endsWith "(" || acc.endsWith "!" then acc ++ w
    else if w == "(" && (acc.back.isAlphanum || acc.back == '_') then acc ++ w
    else acc ++ " " ++ w
  return (ws.foldl glue "", rd)

/-- ensures C [when P] [;]: C and P as atoms (old(..) cells marked), or the
clause's text among the skipped ones when it says read(..) or does not read. -/
def ensuresClause : P Unit := do
  advance
  let s0 ← get
  let (txt, rd) ← skipToEnd
  let endPos := (← get).pos
  set s0
  let body : P (List Atom × List Atom) := do
    modify fun s => { s with clause := true, inOld := false }
    let g ← cond
    let w ← if isId (← peek) "when" then do advance; cond else pure []
    if isP (← peek) ";" then advance
    if (← get).pos != endPos then fail "ensures: trailing tokens"
    return (g, w)
  let r ← if rd then pure none else attempt body
  modify fun s => { s with pos := endPos, clause := false, inOld := false }
  match r with
  | some (g, w) => modify fun s => { s with ens := s.ens.push { goal := g, pre := w, text := txt } }
  | none => modify fun s => { s with skipped := s.skipped.push txt }

/-- modifies L: its entries (a scalar, a whole map, or a cell). A list the
bridge does not read leaves the op without a modifies statement. -/
def modifiesClause : P Unit := do
  advance
  let s0 ← get
  let (txt, _) ← skipToEnd
  let endPos := (← get).pos
  set s0
  let r ← attempt (show P (List ModCell) from do
      let mut ms : Array ModCell := #[]
      repeat
        let n ← expectId
        let some st ← findState n | fail s!"modifies: unknown state {n}"
        let sd := (← get).states[st]!
        if sd.d.kind == 0 then
          ms := ms.push ⟨st, some (.lit 0), some (.lit 0)⟩
        else if isP (← peek) "[" then
          let k0 ← key
          let k1 ← if sd.d.kind == 2 then (if isP (← peek) "[" then some <$> key else pure none)
            else pure (some (.lit 0))
          ms := ms.push ⟨st, some k0, k1⟩
        else
          ms := ms.push ⟨st, none, none⟩
        if isP (← peek) "," then advance else break
      if isP (← peek) ";" then advance
      if (← get).pos != endPos then fail "modifies: trailing tokens"
      return ms.toList)
  modify fun s => { s with pos := endPos }
  match r with
  | some ms => modify fun s => { s with mods := some ((s.mods.getD []) ++ ms) }
  | none => modify fun s => { s with skipped := s.skipped.push ("modifies " ++ txt), mods := none }

/-- From an op's ')' to its body's '{': ensures and modifies read, the other
clauses and a facts block skipped. -/
partial def opClauses : P Unit := do
  let rec go (d : Int) (badMods : Bool) : P Bool := do
    let t ← peek
    if t == .eof then fail "no op body"
    if d == 0 && isP t "{" then return badMods
    if d == 0 && isId t "ensures" then ensuresClause; go d badMods
    else if d == 0 && isId t "modifies" then
      modifiesClause
      go d (badMods || (← get).mods.isNone)
    else if isId t "facts" && isP (← peekN 1) "{" then
      advance; advance
      let rec skipB (e : Nat) : P Unit := do
        match ← next with
        | .eof => fail "unterminated facts"
        | .p "{" => skipB (e + 1)
        | .p "}" => if e == 0 then return () else skipB (e - 1)
        | _ => skipB e
      skipB 0
      go d badMods
    else
      advance
      if isP t "(" || isP t "[" then go (d + 1) badMods
      else if isP t ")" || isP t "]" then go (d - 1) badMods
      else go d badMods
  let bad ← go 0 false
  if bad then modify fun s => { s with mods := none }

def opDecl : P Unit := do
  expectWord "op"
  let name ← expectId
  modify fun s => { s with params := #[], locals := #[], nlets := 0, inOp := true }
  expectP "("
  let mut first := true
  while !isP (← peek) ")" do
    if !first then expectP ","
    paramDecl
    first := false
  advance
  modify fun s => { s with ens := #[], skipped := #[], mods := none }
  opClauses
  let body ← block
  let s ← get
  let ps := s.params.toList.map fun p => ({ name := p.name, ty := p.ty, role := p.role } : Param)
  let cl : OpClauses := { op := name, ens := s.ens.toList, skipped := s.skipped.toList, mods := s.mods }
  set { s with ops := s.ops.push { name, params := ps, body }, inOp := false, opcl := s.opcl.push cl }

def bvarDecl : P String := do
  expectP "["
  let n ← expectId
  expectP ":"; let _ ← expectId; expectP "]"
  return n

/-- Whether the invariant's tokens (to its ';') say old( or when: a step invariant. -/
def isStep : P Bool := do
  let s ← get
  let mut i := s.pos
  let mut r := false
  while i < s.toks.size do
    let t := s.toks[i]!
    if isP t ";" then break
    if isId t "when" then r := true
    if isId t "old" && isP (s.toks.getD (i + 1) .eof) "(" then r := true
    i := i + 1
  return r

def invDecl : P Unit := do
  expectWord "invariant"
  let name ← expectId
  let mut bv : List String := []
  if isP (← peek) "[" then
    bv := [← bvarDecl]
    if isP (← peek) "[" then bv := bv ++ [← bvarDecl]
  expectP ":"
  if ← isStep then
    skipStmt
    modify fun s => { s with invs := s.invs.push { name, kind := 3, atoms := [] } }
    return
  -- sum(m) == x;  x == sum(m);
  let t0 ← peek; let t1 ← peekN 1; let t2 ← peekN 2; let t3 ← peekN 3; let t4 ← peekN 4
  let t5 ← peekN 5; let t6 ← peekN 6
  if bv.isEmpty && isId t0 "sum" && isP t4 "==" && (match t5 with | .id _ => true | _ => false) && isP t6 ";" then
    let .id m := t2 | fail "sum"
    let .id x := t5 | fail "sum"
    let some ms ← findState m | fail "sum state"
    let some xs ← findState x | fail "sum scalar"
    let _ := t1; let _ := t3
    skipStmt
    modify fun s => { s with invs := s.invs.push { name, kind := 1, atoms := [], sumSt := ms, scalarSt := xs } }
    return
  if bv.isEmpty && (match t0 with | .id _ => true | _ => false) && isP t1 "==" && isId t2 "sum" && isP t6 ";" then
    let .id x := t0 | fail "sum"
    let .id m := t4 | fail "sum"
    let some ms ← findState m | fail "sum state"
    let some xs ← findState x | fail "sum scalar"
    skipStmt
    modify fun s => { s with invs := s.invs.push { name, kind := 1, atoms := [], sumSt := ms, scalarSt := xs } }
    return
  modify fun s => { s with bvars := bv }
  let as ← cond
  modify fun s => { s with bvars := [] }
  expectP ";"
  modify fun s => { s with invs := s.invs.push { name, kind := if bv.isEmpty then 0 else 2, atoms := as } }

partial def program : P Unit := do
  expectWord "ledger"
  let _ ← expectId
  if let .id _ ← peek then advance
  expectP ";"
  let rec go : P Unit := do
    let t ← peek
    match t with
    | .eof => return ()
    | .id "state" | .id "extern" => stateDecl; go
    | .id "const" => constDecl; go
    | .id "guard" => skipStmt; go
    | .id "invariant" => invDecl; go
    | .id "op" => opDecl; go
    | .id "node" => skipStmt; go
    | _ => fail "expected a declaration"
  go

/-- The spec a tl-ledger source stands for. -/
def spec (src : String) : Except String Spec := do
  let toks ← lex src
  let ((), s) ← program.run { toks }
  let name := match toks[1]? with | some (Tok.id n) => n | _ => ""
  return { name, states := s.states.toList.map (·.d), ops := s.ops.toList, invs := s.invs.toList }

/-- Each op's ensures and modifies clauses, in op order. -/
def clauses (src : String) : Except String (List OpClauses) := do
  let toks ← lex src
  let ((), s) ← program.run { toks }
  return s.opcl.toList

end Ledger.Parse

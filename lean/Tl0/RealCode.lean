/-
  Real-code differential fuzzing for tl0: runs whole, unmutated functions
  from src-tl (exec/word.tl, u256.tl, lib/mem.tl, std/, crypto/, ledger
  gen0/pc_lg output, rlp, snappy, etc.) with diverse edge-case and random
  inputs (limb boundaries, 0, 2^64-1, aliasing and overlapping spans, max
  and block-boundary lengths, structured bytes, global-state seeding),
  comparing Lean's evaluator against tl0c at multiple optimization levels
  and pass toggles (TL_OPT=0/1/2, TL_OPT_OFF=...).
-/
import Tl0.Parse
import Tl0.Gen
import Tl0.Mutate
import Tl0.Print
import Tl0.Diff

namespace Tl0.RealCode
open Tl0.Parse Tl0.Gen Tl0.Mutate

/-- Limb-boundary, bit-boundary and crypto-prime-adjacent 64-bit values. -/
def realEdges : List Nat :=
  [0, 1, 2, 3, 4, 7, 8, 15, 16, 24, 31, 32, 33, 48, 63, 64, 65,
   127, 128, 136, 200, 213, 255, 256, 511, 512, 1024, 4096,
   65535, 65536, 0x7fffffff, 0x80000000, 0xffffffff, 0x100000000,
   0x0101010101010101, 0x5555555555555555, 0xaaaaaaaaaaaaaaaa,
   0x7fffffffffffffff, 0x8000000000000000, 0x8000000000000001,
   0xffffffff00000001, 0xfffffffefffffc2f, 0xffffffffffffffed,
   0x30644e72e131a029, 0xb9feffffffffaaaa,
   18446744073709551613, 18446744073709551614, 18446744073709551615]

/-- Length / count / shift / block-boundary edge values. -/
def lenEdges : List Nat :=
  [0, 1, 2, 3, 4, 7, 8, 9, 15, 16, 17, 24, 31, 32, 33, 48, 63, 64, 65,
   96, 127, 128, 136, 192, 200, 213, 255, 256]

def isCountParam (name : String) : Bool :=
  ["rounds", "r", "seek", "iter", "steps", "nblocks", "nlimbs", "nwords", "depth", "level"].contains name

def extremeLens : List Nat :=
  [0, 1, 63, 64, 65, 128, 255, 256, 512,
   0x7fffffffffffffff, 0x8000000000000000, 18446744073709551614, 18446744073709551615]

def isLenParam (name : String) : Bool :=
  name.endsWith "len" || name.endsWith "_n" ||
  ["n", "len", "dn", "sn", "an", "bn", "outn", "ctxn", "srcn", "dstn", "keyn", "msgn",
   "cap", "k", "off", "idx", "i", "j", "m", "rounds", "nb", "nw", "limbs", "bits",
   "shift", "sh", "bit", "pos", "w", "r", "cnt", "count", "size", "sz", "max", "lim",
   "end", "start", "o", "l", "nbytes", "nwords", "nlimbs", "nblocks", "width", "depth",
   "steps"].contains name

/-- Collect all function names directly called in a function's body. -/
partial def callsInExpr : Expr → List String
  | .index _ i => callsInExpr i
  | .bin _ a b => callsInExpr a ++ callsInExpr b
  | .lnot a => callsInExpr a
  | .call f as => f :: as.flatMap callsInExpr
  | .intr _ as => as.flatMap callsInExpr
  | .write a _ b c => callsInExpr a ++ callsInExpr b ++ callsInExpr c
  | _ => []

partial def callsInStmt : Stmt → List String
  | .decl _ e | .assign _ e | .expr e | .ret (some e) => callsInExpr e
  | .store _ i e => callsInExpr i ++ callsInExpr e
  | .ite c t f => callsInExpr c ++ t.flatMap callsInStmt ++ f.flatMap callsInStmt
  | .while c _ b => callsInExpr c ++ b.flatMap callsInStmt
  | _ => []

def allCalledNames (fns : List Fn) : List String := Id.run do
  let mut seen : List String := []
  for f in fns do
    for c in f.body.flatMap callsInStmt do
      unless seen.contains c do seen := c :: seen
  return seen

/-- Globals potentially written by any function in the corpus. -/
partial def writtenExpr : Expr → List String
  | .addr g => [g]
  | .index _ i => writtenExpr i
  | .bin _ a b => writtenExpr a ++ writtenExpr b
  | .lnot a => writtenExpr a
  | .call _ as | .intr _ as => as.flatMap writtenExpr
  | .write a _ b c => writtenExpr a ++ writtenExpr b ++ writtenExpr c
  | _ => []

partial def writtenStmt : Stmt → List String
  | .assign x e => x :: writtenExpr e
  | .store g i e => g :: writtenExpr i ++ writtenExpr e
  | .decl _ e | .expr e | .ret (some e) => writtenExpr e
  | .ite c t f => writtenExpr c ++ t.flatMap writtenStmt ++ f.flatMap writtenStmt
  | .while c _ b => writtenExpr c ++ b.flatMap writtenStmt
  | _ => []

/-- Check that every variable referenced in a function is a param, declared local, or global. -/
partial def exprVarsOk (known : List String) : Expr → Bool
  | .var x => known.contains x
  | .index g i => known.contains g && exprVarsOk known i
  | .addr g => known.contains g
  | .bin _ a b => exprVarsOk known a && exprVarsOk known b
  | .lnot a => exprVarsOk known a
  | .call _ as | .intr _ as => as.all (exprVarsOk known)
  | .write a g b c => known.contains g && exprVarsOk known a && exprVarsOk known b && exprVarsOk known c
  | _ => true

partial def stmtsVarsOk (known : List String) : List Stmt → Bool
  | [] => true
  | st :: rest =>
    match st with
    | .decl x e => exprVarsOk known e && stmtsVarsOk (x :: known) rest
    | .assign x e => known.contains x && exprVarsOk known e && stmtsVarsOk known rest
    | .store g i e => known.contains g && exprVarsOk known i && exprVarsOk known e && stmtsVarsOk known rest
    | .expr e => exprVarsOk known e && stmtsVarsOk known rest
    | .ret none => stmtsVarsOk known rest
    | .ret (some e) => exprVarsOk known e && stmtsVarsOk known rest
    | .ite c t f => exprVarsOk known c && stmtsVarsOk known t && stmtsVarsOk known f && stmtsVarsOk known rest
    | .while c _ b => exprVarsOk known c && stmtsVarsOk known b && stmtsVarsOk known rest
    | .brk | .cont => stmtsVarsOk known rest

def fnVarsOk (gNames : List String) (f : Fn) : Bool :=
  stmtsVarsOk (f.params ++ gNames) f.body

/-- True if expression e is a base pointer (or base plus/minus offset) derived from one of names.
    Crucially, only the left operand of + / - / wadd / wsub propagates pointerhood,
    so let end = p + len does NOT misclassify len as a pointer. -/
partial def isBasePtr (names : List String) : Expr → Bool
  | .var x => names.contains x
  | .bin .add a _ | .bin .sub a _ => isBasePtr names a
  | .intr .wadd [a, _] | .intr .wsub [a, _] => isBasePtr names a
  | _ => false

/-- Collect locals that hold a parameter as a base pointer (or base plus/minus offset). -/
partial def aliasLocals (x : String) (body : List Stmt) : List String := Id.run do
  let mut aliases : List String := [x]
  for _ in [0:4] do
    let rec walk (ss : List Stmt) (acc : List String) : List String :=
      ss.foldl (fun acc st => match st with
        | .decl y e | .assign y e =>
          if isBasePtr acc e && !acc.contains y then y :: acc else acc
        | .ite _ t f => walk f (walk t acc)
        | .while _ _ b => walk b acc
        | _ => acc) acc
    aliases := walk body aliases
  return aliases

/-- Improved pointer-parameter inference: tracks base-pointer local aliases + 12 fixpoint rounds. -/
def pointerParamsRich (fns : List Fn) : List (String × List Bool) := Id.run do
  let aliasTbl : List (String × List (List String)) := fns.map fun f =>
    (f.name, f.params.map fun x => aliasLocals x f.body)
  let mut tbl : List (String × List Bool) := fns.map fun f => (f.name, f.params.map fun _ => false)
  for _ in [0:12] do
    tbl := fns.map fun f =>
      let pAliases := (aliasTbl.lookup f.name).getD []
      (f.name, (List.range f.params.length).map fun pi =>
        let pname := f.params[pi]!
        let names := pAliases.getD pi [pname]
        let isPtrExpr (e : Expr) : Bool :=
          if isLenParam pname then
            match e with | .var x => x == pname | _ => false
          else
            isBasePtr names e
        f.body.any (stmtHas fun e => match e with
          | .intr i (a :: r) =>
            ([Intr.load8, .load64, .store8, .store64, .load32, .store32, .store64nt,
              .vzero, .viszero, .prefetch].contains i && isPtrExpr a) ||
            ((i == .vcopy || i == .veq) && (isPtrExpr a || (r.head?.map isPtrExpr).getD false))
          | .call g as =>
            let ps := (tbl.lookup g).getD []
            (List.range as.length).any fun k => ps.getD k false && isPtrExpr as[k]!
          | _ => false))
  return tbl

/-- Synthetic pure-core stubs for common non-core leaves when not already resolved. -/
def stubRtCall2 : Fn :=
  { name := "rt_call2", params := ["f", "a", "b"],
    body := [.expr (.intr .exit [.num 99]), .ret (some (.num 0))] }

def stubBjInit : Fn :=
  { name := "bj_init", params := [], body := [.ret (some (.num 0))] }

def stubPut1 : Fn :=
  { name := "put", params := ["c"],
    body := [.store "rc_ob" (.num 0) (.bin .band (.var "c") (.num 255)),
             .expr (.write (.num 1) "rc_ob" (.num 0) (.num 1)),
             .ret (some (.num 0))] }

/-- In-memory deterministic 256-bit KV store for ledger pc_lg_* modules. -/
def kvGlobals : List Global :=
  [{ name := "rc_kv_k", ty := .array .u64 48 },
   { name := "rc_kv_v", ty := .array .u64 64 },
   { name := "rc_kv_n", ty := .scalar .u64 },
   { name := "rc_kv_seed", ty := .scalar .u64 },
   { name := "rc_ael_buf", ty := .array .u8 544 }]

def kvGetFn (name : String) : Fn :=
  { name, params := ["d", "s", "k0", "k1"],
    body := [
      .decl "a0" (.intr .load64 [.var "k0"]),
      .decl "a1" (.intr .load64 [.var "k1"]),
      .decl "i" (.num 0),
      .while (.bin .lt (.var "i") (.var "rc_kv_n")) 16 [
        .decl "b" (.bin .mul (.var "i") (.num 3)),
        .ite (.bin .land (.bin .eq (.index "rc_kv_k" (.var "b")) (.var "s"))
              (.bin .land (.bin .eq (.index "rc_kv_k" (.bin .add (.var "b") (.num 1))) (.var "a0"))
                          (.bin .eq (.index "rc_kv_k" (.bin .add (.var "b") (.num 2))) (.var "a1"))))
          [ .decl "vb" (.bin .mul (.var "i") (.num 4)),
            .expr (.intr .store64 [.var "d", .index "rc_kv_v" (.var "vb")]),
            .expr (.intr .store64 [.bin .add (.var "d") (.num 8), .index "rc_kv_v" (.bin .add (.var "vb") (.num 1))]),
            .expr (.intr .store64 [.bin .add (.var "d") (.num 16), .index "rc_kv_v" (.bin .add (.var "vb") (.num 2))]),
            .expr (.intr .store64 [.bin .add (.var "d") (.num 24), .index "rc_kv_v" (.bin .add (.var "vb") (.num 3))]),
            .ret (some (.num 0)) ]
          [],
        .assign "i" (.bin .add (.var "i") (.num 1))
      ],
      .decl "h" (.bin .bxor (.intr .wadd [.var "rc_kv_seed", .var "s"]) (.bin .bxor (.var "a0") (.var "a1"))),
      .expr (.intr .store64 [.var "d", .bin .band (.var "h") (.num 0xffff)]),
      .expr (.intr .store64 [.bin .add (.var "d") (.num 8), .num 0]),
      .expr (.intr .store64 [.bin .add (.var "d") (.num 16), .num 0]),
      .expr (.intr .store64 [.bin .add (.var "d") (.num 24), .num 0]),
      .ret (some (.num 0))
    ] }

def kvPutFn (name : String) : Fn :=
  { name, params := ["s", "k0", "k1", "v"],
    body := [
      .decl "a0" (.intr .load64 [.var "k0"]),
      .decl "a1" (.intr .load64 [.var "k1"]),
      .decl "i" (.num 0),
      .while (.bin .lt (.var "i") (.var "rc_kv_n")) 16 [
        .decl "b" (.bin .mul (.var "i") (.num 3)),
        .ite (.bin .land (.bin .eq (.index "rc_kv_k" (.var "b")) (.var "s"))
              (.bin .land (.bin .eq (.index "rc_kv_k" (.bin .add (.var "b") (.num 1))) (.var "a0"))
                          (.bin .eq (.index "rc_kv_k" (.bin .add (.var "b") (.num 2))) (.var "a1"))))
          [ .decl "vb" (.bin .mul (.var "i") (.num 4)),
            .store "rc_kv_v" (.var "vb") (.intr .load64 [.var "v"]),
            .store "rc_kv_v" (.bin .add (.var "vb") (.num 1)) (.intr .load64 [.bin .add (.var "v") (.num 8)]),
            .store "rc_kv_v" (.bin .add (.var "vb") (.num 2)) (.intr .load64 [.bin .add (.var "v") (.num 16)]),
            .store "rc_kv_v" (.bin .add (.var "vb") (.num 3)) (.intr .load64 [.bin .add (.var "v") (.num 24)]),
            .ret (some (.num 0)) ]
          [],
        .assign "i" (.bin .add (.var "i") (.num 1))
      ],
      .ite (.bin .lt (.var "rc_kv_n") (.num 16))
        [ .decl "slot" (.var "rc_kv_n"),
          .assign "rc_kv_n" (.bin .add (.var "slot") (.num 1)),
          .decl "b" (.bin .mul (.var "slot") (.num 3)),
          .store "rc_kv_k" (.var "b") (.var "s"),
          .store "rc_kv_k" (.bin .add (.var "b") (.num 1)) (.var "a0"),
          .store "rc_kv_k" (.bin .add (.var "b") (.num 2)) (.var "a1"),
          .decl "vb" (.bin .mul (.var "slot") (.num 4)),
          .store "rc_kv_v" (.var "vb") (.intr .load64 [.var "v"]),
          .store "rc_kv_v" (.bin .add (.var "vb") (.num 1)) (.intr .load64 [.bin .add (.var "v") (.num 8)]),
          .store "rc_kv_v" (.bin .add (.var "vb") (.num 2)) (.intr .load64 [.bin .add (.var "v") (.num 16)]),
          .store "rc_kv_v" (.bin .add (.var "vb") (.num 3)) (.intr .load64 [.bin .add (.var "v") (.num 24)]) ]
        [],
      .ret (some (.num 0))
    ] }

def kvPforgetFn (name : String) : Fn :=
  { name, params := ["s", "k0", "k1"], body := [.ret (some (.num 0))] }

def kvPfreshFn (name : String) : Fn :=
  { name, params := [], body := [.ret (some (.num 0))] }

def kvAelFn (name : String) : Fn :=
  { name, params := ["j", "k"],
    body := [.ret (some (.bin .add (.addr "rc_ael_buf") (.bin .mul (.bin .band (.var "k") (.num 15)) (.num 32))))] }

structure RealCorpus where
  globals : List Global
  fns : List Fn
  /-- All real src-tl functions runnable by this harness (excludes synthetic stubs). -/
  targets : List String
  ptrParams : List (String × List Bool)
  writtenGlobals : List String
  structs : List (String × List (String × String)) := []
  enums : List (String × List (String × Nat)) := []
  usesKv : Bool := false

/-- Built-in compiler target constants + common sys.tl constants that files assume exist. -/
def builtinConsts : List (String × Nat) :=
  [("TL_WASM", 0), ("TL_WASM_TF", 0), ("U64_ALL", 18446744073709551615)]

/-- Load real src-tl source(s) into a runnable RealCorpus. -/
def loadCorpus (src : String) : Except String RealCorpus := do
  let toks ← lex src
  let (its0, _) ← itemsLenient.run { toks }
  let definedConsts : List String := its0.toList.filterMap fun it => match it with
    | .const n _ => some n | _ => none
  let mut preIts : Array Item := #[]
  for (cn, cv) in builtinConsts do
    unless definedConsts.contains cn do
      preIts := preIts.push (.const cn (.num (BitVec.ofNat 64 cv)))
  let its := preIts ++ its0
  let ctx0 ← Parse.decls its (lenient := true)
  let raw0 : List Fn := its0.toList.filterMap fun it => match it with | .fn f => some f | _ => none
  let mut raw : List Fn := []
  let mut rawNames : List String := []
  for f in raw0 do
    unless rawNames.contains f.name do
      raw := raw ++ [f]
      rawNames := f.name :: rawNames
  let mut synthNames : List String := []
  let mut extraG : List Global := []
  let mut usesKv := false
  let called := allCalledNames raw
  -- Auto-add BLS12-381 _tl forwarders (e.g. ct_fp_add -> ct_fp_add_tl)
  let mut fwdFns : List Fn := []
  for f in raw do
    if f.name.endsWith "_tl" && f.name.length > 3 then
      let base := (f.name.take (f.name.length - 3)).toString
      if !rawNames.contains base && called.contains base then
        let fwd : Fn := { name := base, params := f.params, body := [.ret (some (.call f.name (f.params.map Expr.var)))] }
        fwdFns := fwdFns ++ [fwd]
        rawNames := base :: rawNames
        synthNames := base :: synthNames
  raw := raw ++ fwdFns
  for stub in [rtFatal, stubRtCall2, stubBjInit, stubPut1] do
    if !rawNames.contains stub.name && called.contains stub.name then
      raw := stub :: raw
      rawNames := stub.name :: rawNames
      synthNames := stub.name :: synthNames
  -- Replace unresolvable tlg_* host adapters with deterministic pure-core KV store
  let isTlgHost (nm : String) : Bool :=
    nm.startsWith "tlg_" &&
      (nm.endsWith "_get" || nm.endsWith "_put" || nm.endsWith "_pforget" ||
       nm.endsWith "_pfresh" || nm.endsWith "_ael")
  let makeTlgStub (nm : String) : Option Fn :=
    if nm.endsWith "_get" then some (kvGetFn nm)
    else if nm.endsWith "_put" then some (kvPutFn nm)
    else if nm.endsWith "_pforget" then some (kvPforgetFn nm)
    else if nm.endsWith "_pfresh" then some (kvPfreshFn nm)
    else if nm.endsWith "_ael" then some (kvAelFn nm)
    else none
  let allGNames0 := ctx0.globals.map (·.name)
  let rcObG : Global := { name := "rc_ob", ty := .array .u8 8 }
  let trialGlobals := if allGNames0.contains "rc_ob" then ctx0.globals else rcObG :: ctx0.globals
  let trialCtx : Parse.Ctx := { ctx0 with globals := trialGlobals, fns := rawNames }
  let mut raw2 : List Fn := []
  let mut kvNeeded := false
  for f in raw do
    if isTlgHost f.name then
      match f.body.mapM (rstmt trialCtx) with
      | .ok _ => raw2 := raw2 ++ [f]
      | .error _ =>
        match makeTlgStub f.name with
        | some sf =>
          raw2 := raw2 ++ [sf]
          synthNames := f.name :: synthNames
          kvNeeded := true
        | none => raw2 := raw2 ++ [f]
    else
      raw2 := raw2 ++ [f]
  let called2 := allCalledNames raw2
  for nm in called2 do
    if isTlgHost nm && !rawNames.contains nm then
      match makeTlgStub nm with
      | some sf =>
        raw2 := sf :: raw2
        rawNames := nm :: rawNames
        synthNames := nm :: synthNames
        kvNeeded := true
      | none => pure ()
  if kvNeeded then
    usesKv := true
    for g in kvGlobals do
      unless allGNames0.contains g.name do extraG := extraG ++ [g]
  let allGlobals := ctx0.globals ++ extraG
  let resGlobals := if allGNames0.contains "rc_ob" then allGlobals else rcObG :: allGlobals
  let gNames := resGlobals.map (·.name)
  let ctxBase : Parse.Ctx := { ctx0 with globals := resGlobals }
  -- Fixpoint drop functions that cannot resolve in the core or reference undeclared vars/consts
  let mut keep := raw2
  let mut done := false
  let mut out : List Fn := []
  while !done do
    let ctx : Parse.Ctx := { ctxBase with fns := keep.map (·.name) }
    let res := keep.map fun f => (f, f.body.mapM (rstmt ctx))
    let ok := res.filterMap fun (f, r) => match r with
      | .ok b =>
        let f' := { f with body := b }
        if fnVarsOk gNames f' then some f' else none
      | .error _ => none
    done := ok.length == keep.length
    keep := keep.filter fun f => ok.any (·.name == f.name)
    out := ok
  let targets := out.filter (fun f => !synthNames.contains f.name && f.name != "main") |>.map (·.name)
  let mut wgs : List String := []
  for f in out do
    for g in f.body.flatMap writtenStmt do
      unless wgs.contains g do wgs := g :: wgs
  return {
    globals := allGlobals,
    fns := out,
    targets,
    ptrParams := pointerParamsRich out,
    writtenGlobals := wgs,
    structs := ctx0.structs.map fun (n, fs) => (n, fs.map fun (f, t) => (f, t.show)),
    enums := ctx0.enums,
    usesKv
  }

/-- Harness output helper using unique names rc_ob / rc_put so it never clashes with corpus put. -/
def rcPutFn : Fn :=
  { name := "rc_put", params := ["v"],
    body := [
      .decl "i" (.num 0),
      .while (.bin .lt (.var "i") (.num 8)) 8 [
        .store "rc_ob" (.var "i") (.bin .band (.bin .shr (.var "v") (.bin .mul (.num 8) (.var "i"))) (.num 255)),
        .assign "i" (.bin .add (.var "i") (.num 1))
      ],
      .expr (.write (.num 1) "rc_ob" (.num 0) (.num 8)),
      .ret (some (.num 0))
    ] }

def rcPutCall (e : Expr) : Stmt := .expr (.call "rc_put" [e])

/-- Fold an array or aggregate at address a of nw 64-bit words into one checksum word. -/
def rcFoldFn : Fn :=
  { name := "rc_fold", params := ["a", "nw"],
    body := [
      .decl "h" (.num 0x9e3779b97f4a7c15),
      .decl "i" (.num 0),
      .while (.bin .lt (.var "i") (.var "nw")) 1024 [
        .decl "v" (.intr .load64 [.bin .add (.var "a") (.bin .mul (.var "i") (.num 8))]),
        .assign "h" (.intr .wadd [.bin .bxor (.intr .rotl [.var "h", .num 7]) (.var "v"), .num 0x9e3779b97f4a7c15]),
        .assign "i" (.bin .add (.var "i") (.num 1))
      ],
      .expr (.call "rc_put" [.var "h"]),
      .ret (some (.num 0))
    ] }

/-- Fill a buffer word according to input profile (0..7). -/
def genLimb (prof j : Nat) : GenM Nat := do
  match prof with
  | 0 => return 0
  | 1 =>
    let xs : List Nat := [18446744073709551615, 18446744073709551614, 0, 1, 0x8000000000000000, 0x7fffffffffffffff]
    if j == 0 && (← chance 50) then return 18446744073709551615
    pick xs
  | 2 => pick realEdges
  | 6 =>
    let pool : List Nat :=
      [0x3031323334353637, 0x6162636465663839, 0x7b2261223a312c22, 0x3078666630306161,
       0x80c08182f8f70001, 0x2000040810204080, 0x0000000000000000, 0xffffffffffffffff]
    pick pool
  | _ =>
    if ← chance 35 then pick realEdges else pure (← next).toNat

/-- Generate a scalar argument given its name and input profile. -/
def genScalar (pname : String) (prof : Nat) (hasPtrs : Bool := false) : GenM Nat := do
  if isCountParam pname then
    match prof with
    | 0 => return 0
    | 5 => pick [0, 1, 2, 4, 8, 12, 16, 32]
    | _ => pick [0, 1, 2, 3, 4, 6, 8, 10, 12, 16]
  else if isLenParam pname then
    match prof with
    | 0 => pick [0, 1, 8, 32]
    | 5 => if hasPtrs then pick [0, 1, 63, 64, 65, 127, 128, 136, 200, 213, 255, 256]
           else if ← chance 50 then pick extremeLens else pick lenEdges
    | _ => if hasPtrs then pick lenEdges
           else if ← chance 80 then pick lenEdges else pick extremeLens
  else
    match prof with
    | 0 => return 0
    | 1 => pick [0, 1, 18446744073709551614, 18446744073709551615, 0x7fffffffffffffff, 0x8000000000000000]
    | 2 => pick realEdges
    | 5 => pick extremeLens
    | _ => if ← chance 50 then below 65 else if ← chance 60 then pick realEdges else pure (← next).toNat

/-- Fast, faithful dump of written non-pointer globals. -/
def dumpWritten (gs : List Global) (written : List String) : List Stmt :=
  gs.flatMap fun g =>
    if !written.contains g.name then []
    else match g.ty with
    | .scalar _ => [rcPutCall (.var g.name)]
    | .array .u8 n =>
      let m := min n 256
      if m == 0 then [] else [.expr (.write (.num 1) g.name (.num 0) (.num (BitVec.ofNat 64 m)))]
    | .array .u64 n =>
      let m := min n 32
      if m == 0 then []
      else if m ≤ 16 then (List.range m).map fun k => rcPutCall (.index g.name (.num (BitVec.ofNat 64 k)))
      else [.expr (.call "rc_fold" [.addr g.name, .num (BitVec.ofNat 64 m)])]
    | .agg _ sz =>
      let nw := min (sz / 8) 32
      if nw == 0 then [] else [.expr (.call "rc_fold" [.addr g.name, .num (BitVec.ofNat 64 nw)])]

/-- Build a real-code differential harness calling tname directly (unmutated!) with profile prof. -/
def harness (c : RealCorpus) (tname : String) (seed : UInt64) (profOverride : Option Nat := none) : Program := Id.run do
  let gen : GenM Program := do
    let some tf := c.fns.find? (·.name == tname) | return default
    let prof := profOverride.getD (← below 8)
    let ptrs := (c.ptrParams.lookup tname).getD (tf.params.map fun _ => false)
    let mut body : Array Stmt := #[]
    if c.usesKv then
      let kvSeed ← if ← chance 40 then pick realEdges else pure (← next).toNat
      body := body.push (.assign "rc_kv_seed" (.num (BitVec.ofNat 64 kvSeed)))
    for initFn in ["w_init", "sk_init", "bls_init"] do
      if initFn != tname then
        if let some f := c.fns.find? (·.name == initFn) then
          if f.params.isEmpty then
            body := body.push (.expr (.call initFn []))
    let wantGlobalSeed := tf.params.isEmpty || (← chance 25)
    if wantGlobalSeed then
      let mut seeded := 0
      for g in c.globals do
        if seeded >= 3 then break
        if g.init.isSome || g.name.startsWith "rc_" then continue
        match g.ty with
        | .array .u64 n =>
          if n > 0 && n ≤ 64 && c.writtenGlobals.contains g.name then
            let m := min n 16
            for j in [0:m] do
              let v ← genLimb prof j
              body := body.push (.store g.name (.num (BitVec.ofNat 64 j)) (.num (BitVec.ofNat 64 v)))
            seeded := seeded + 1
        | .array .u8 n =>
          if n > 0 && n ≤ 128 && c.writtenGlobals.contains g.name then
            let m := min n 32
            for j in [0:m] do
              let v ← genLimb prof j
              body := body.push (.store g.name (.num (BitVec.ofNat 64 j)) (.num (BitVec.ofNat 64 (v % 256))))
            seeded := seeded + 1
        | _ => pure ()
    let mut args : Array Expr := #[]
    let mut allocBases : Array String := #[]
    let mut firstPtr : Option String := none
    let nPtrs := (List.range tf.params.length).filter (fun k => ptrs.getD k false) |>.length
    let useExactAlias := nPtrs ≥ 2 && (prof == 3 || (prof != 0 && prof != 4 && (← chance 15)))
    let useOverlap := nPtrs ≥ 2 && !useExactAlias && (prof == 4 || (prof != 0 && (← chance 15)))
    if useOverlap then
      body := body.push (.decl "rc_slab" (.intr .arenaAlloc [.num 16384]))
      for j in [0:32] do
        let v ← genLimb prof j
        body := body.push (.expr (.intr .store64 [.bin .add (.var "rc_slab") (.num (BitVec.ofNat 64 (8 * j))),
          .num (BitVec.ofNat 64 v)]))
      allocBases := allocBases.push "rc_slab"
    let mut ptrIdx := 0
    for k in [0:tf.params.length] do
      let pname := tf.params[k]!
      if ptrs.getD k false then
        let p := s!"rc_p{k}"
        if useOverlap then
          let offs : List Nat := [0, 8, 16, 24, 32, 1, 3, 7, 64]
          let off ← if ptrIdx == 0 then pick [0, 8, 16, 32] else pick offs
          body := body.push (.decl p (.bin .add (.var "rc_slab") (.num (BitVec.ofNat 64 off))))
        else if useExactAlias && firstPtr.isSome && (ptrIdx == 1 || (← chance 60)) then
          body := body.push (.decl p (.var firstPtr.get!))
        else
          body := body.push (.decl p (.intr .arenaAlloc [.num 8192]))
          for j in [0:16] do
            let v ← genLimb prof j
            body := body.push (.expr (.intr .store64 [.bin .add (.var p) (.num (BitVec.ofNat 64 (8 * j))),
              .num (BitVec.ofNat 64 v)]))
          if firstPtr.isNone then firstPtr := some p
          allocBases := allocBases.push p
        args := args.push (.var p)
        ptrIdx := ptrIdx + 1
      else
        let v ← genScalar pname prof (nPtrs > 0)
        args := args.push (.num (BitVec.ofNat 64 v))
    body := body.push (.decl "rc_r" (.call tname args.toList))
    if c.fns.any (fun f => f.body.any (stmtHas fun e => match e with
        | .intr .store64nt _ => true | _ => false)) then
      body := body.push (.expr (.intr .mfence []))
    body := body.push (rcPutCall (.var "rc_r"))
    for p in allocBases do
      for j in [0:16] do
        body := body.push (rcPutCall (.intr .load64 [.bin .add (.var p) (.num (BitVec.ofNat 64 (8 * j)))]))
      body := body.push (.expr (.call "rc_fold" [.bin .add (.var p) (.num 128), .num 16]))
    body := body.push (.ret (some (.num 0)))
    let isPtrG := fun (g : String) => c.fns.any fun f => f.body.any (stmtHas fun e => match e with
      | .intr .arenaAlloc _ => true | _ => false) && f.body.any fun s => match s with
        | .assign x (.intr .arenaAlloc _) => x == g | _ => false
    let shown := c.globals.filter fun g => !isPtrG g.name && !g.name.startsWith "rc_ob"
    let dumpFn : Fn := { name := "rc_dump", params := [], body := dumpWritten shown c.writtenGlobals ++ [.ret (some (.num 0))] }
    let mainFn : Fn := { name := "main", params := [], body := [
      .decl "r" (.call "rc_body" []),
      .expr (.call "rc_dump" []),
      .ret (some (.var "r"))
    ] }
    let gs := if c.globals.any (·.name == "rc_ob") then c.globals else { name := "rc_ob", ty := .array .u8 8 } :: c.globals
    return {
      globals := gs,
      fns := rcPutFn :: rcFoldFn :: c.fns ++
        [{ name := "rc_body", params := [], body := body.toList }, dumpFn, mainFn],
      structs := c.structs,
      enums := c.enums
    }
  return gen.run' seed

/-- Strip use and unitless lines from verbatim tl0 source. -/
def stripNonCoreItems (src : String) : String :=
  String.intercalate "\n" <| (src.splitOn "\n").filter fun line =>
    let t := line.trimAsciiStart.toString
    !(t.startsWith "use " || t.startsWith "unitless ")

/-- Build a CHECKED (non-@legacy) source program keeping the verbatim real src-tl files
(with all @total, @span, @pre, @ensures, @unique attributes intact!) and appending a
@trusted("realcode harness") driver calling tname. This activates tl0c checker proofs
(facts, cse) as well as all conventional optimizations! -/
def checkedSource (rawSrc : String) (c : RealCorpus) (tname : String) (seed : UInt64)
    (profOverride : Option Nat := none) : Option String := do
  let p := harness c tname seed profOverride
  let bodyFn ← p.fns.find? (·.name == "rc_body")
  let dumpFn ← p.fns.find? (·.name == "rc_dump")
  let mainFn ← p.fns.find? (·.name == "main")
  let clean := stripNonCoreItems rawSrc
  let needRtFatal := (c.fns.any (·.name == "rt_fatal")) && (clean.splitOn "fn rt_fatal(").length <= 1
  let rtFatalSrc := if needRtFatal then
    "@trusted(\"realcode harness\") fn rt_fatal(c: u64) -> ! { exit(c); }\n"
    else ""
  let needU64All := (clean.splitOn "U64_ALL").length > 1 && (clean.splitOn "const U64_ALL").length <= 1
  let u64AllSrc := if needU64All then "const U64_ALL = 18446744073709551615;\n" else ""
  let harnessSrc :=
    "var rc_ob: [u8; 8];\n" ++
    rtFatalSrc ++
    "@trusted(\"realcode harness\") " ++ Print.fn rcPutFn ++
    "@trusted(\"realcode harness\") " ++ Print.fn rcFoldFn ++
    "@trusted(\"realcode harness\") " ++ Print.fn bodyFn ++
    "@trusted(\"realcode harness\") " ++ Print.fn dumpFn ++
    "@trusted(\"realcode harness\") " ++ Print.fn mainFn
  return u64AllSrc ++ clean ++ "\n" ++ harnessSrc

end Tl0.RealCode

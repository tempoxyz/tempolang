/-
  ledgerlean: the tl-ledger semantics (Ledger/) as a program.

    ledgerlean summary FILE         the spec the parser bridge builds, in brief
    ledgerlean ast FILE             the Ledger.Spec itself (Repr)
    ledgerlean replay FILE          replay a tlc run transcript of its generator
                                    (g SEED N, then d) on stdin against the Lean
                                    semantics: each op's outcome line, the dump
    ledgerlean gen FILE SEED N      N random ops and environment writes, as
                                    drivers/interp.tl commands (for tlc run)
    ledgerlean check FILE CMDS OUTS gen's commands and tlc run's output for them,
                                    compared op by op with the Lean semantics
-/
import Ledger

open Ledger

def limbsToNat (ls : List Nat) : Nat :=
  ls.zipIdx.foldl (fun acc (l, j) => acc + l * 2 ^ (64 * j)) 0

structure RState where
  store : Store := Store.empty
  /-- argument slots persist between ops (interp.tl's limb slots) -/
  args : Nat → Nat := fun _ => 0
  ops : Nat := 0
  agree : Nat := 0
  diverge : Nat := 0
  outcomes : List (String × Nat) := []
  dumps : Nat := 0
  invFails : Nat := 0

def bump (xs : List (String × Nat)) (k : String) : List (String × Nat) :=
  if xs.any (·.1 == k) then xs.map fun (a, n) => if a == k then (a, n + 1) else (a, n) else xs ++ [(k, 1)]

def outcomeText : Outcome → String
  | .ok => "ok -"
  | .stop (.revert n) => s!"revert {n}"
  | .stop .overflow => "fault overflow"
  | .stop .underflow => "fault underflow"
  | .stop .divzero => "fault division_by_zero"

def outcomeKind : Outcome → String
  | .ok => "ok"
  | .stop (.revert _) => "revert"
  | .stop _ => "fault"

def nums (ws : List String) : List Nat := ws.map fun w => w.toNat!

/-- An o command's arguments for op o: in gen mode (the g transcript) every
parameter is 4 limbs and arrays are empty, as drivers/interp.tl's generator
runs them; else cmd_op's format. -/
def opArgs (o : Op) (ns : List Nat) (args0 : Nat → Nat) (genMode : Bool) :
    (Nat → Nat) × (Nat → List Nat) := Id.run do
  let mut args := args0
  let mut arrs : Nat → List Nat := fun _ => []
  let mut rest := ns
  for (p, i) in o.params.zipIdx do
    if genMode || p.role == 0 then
      args := upd args i (limbsToNat (rest.take 4))
      rest := rest.drop 4
    else if p.role == 1 then
      let n := rest.headD 0
      rest := rest.drop 1
      let vs := (List.range n).map fun k => limbsToNat ((rest.drop (4 * k)).take 4)
      rest := rest.drop (4 * n)
      let arrsOld := arrs
      arrs := fun j => if j = i then vs else arrsOld j
  return (args, arrs)

def words (l : String) : List String := (l.splitOn " ").filter (· ≠ "")

partial def replay (sp : Spec) (lines : List String) (st : RState) (genMode : Bool) : IO RState := do
  match lines with
  | [] => return st
  | l :: rest =>
    match words l with
    | "x" :: ws =>
      let ns := nums ws
      let s := ns.headD 0
      let k0 := limbsToNat ((ns.drop 1).take 4)
      let k1 := limbsToNat ((ns.drop 5).take 4)
      let v := limbsToNat ((ns.drop 9).take 4)
      replay sp rest { st with store := st.store.set (s, k0, k1) v } genMode
    | "o" :: ws =>
      let ns := nums ws
      let k := ns.headD 0
      let some o := sp.ops[k]? | throw (IO.userError s!"no op {k}")
      let (args, arrs) := opArgs o (ns.drop 1) st.args genMode
      let tbl := (List.range 64).toArray.map args
      let args := fun i => tbl.getD i 0
      let (out, s') := runOp sp o args arrs st.store
      let inv := (firstFailing sp s').getD "-"
      let mine := s!"{outcomeText out} {s'.count} {s'.hash} {inv}"
      let (theirs, rest') := match rest with
        | t :: r => (t, r)
        | [] => ("(none)", [])
      let st := { st with store := s', args, ops := st.ops + 1, outcomes := bump st.outcomes (outcomeKind out),
                          invFails := st.invFails + (if inv == "-" then 0 else 1) }
      if mine == theirs.trimAscii.toString then
        replay sp rest' { st with agree := st.agree + 1 } genMode
      else
        IO.println s!"DIVERGE op {o.name}: {l}\n  lean: {mine}\n  tlc:  {theirs}"
        replay sp rest' { st with diverge := st.diverge + 1 } genMode
    | "cell" :: _ =>
      let cellLines := lines.takeWhile fun x => (words x).head? == some "cell"
      let after := lines.drop cellLines.length
      let theirs := cellLines.map fun x => nums ((words x).drop 1)
      let ok := theirs.length == st.store.count && theirs.all fun ns =>
        st.store.get (ns.headD 0, limbsToNat ((ns.drop 1).take 4), limbsToNat ((ns.drop 5).take 4)) ==
          limbsToNat ((ns.drop 9).take 4)
      if !ok then IO.println s!"DIVERGE dump: tlc {theirs.length} cells, lean {st.store.count}"
      replay sp (after.drop 1) { st with dumps := st.dumps + 1, diverge := st.diverge + (if ok then 0 else 1) } genMode
    | "end" :: _ =>
      replay sp rest { st with dumps := st.dumps + 1, diverge := st.diverge + (if st.store.count == 0 then 0 else 1) } genMode
    | "r" :: _ => replay sp rest { st with store := Store.empty } genMode
    | _ => replay sp rest st genMode

def readSpec (file : String) : IO Spec := do
  let src ← IO.FS.readFile file
  match Parse.spec src with
  | .ok sp => return sp
  | .error e => throw (IO.userError s!"{file}: {e}")

def report (sp : Spec) (st : RState) : IO UInt32 := do
  IO.println s!"{sp.name}: {st.ops} ops: agree {st.agree}, diverge {st.diverge}; outcomes {st.outcomes}; invariant failures seen {st.invFails}; dumps {st.dumps}"
  return (if st.diverge == 0 && st.dumps > 0 then 0 else 1)

def main (args : List String) : IO UInt32 := do
  match args with
  | ["ast", f] =>
    IO.println (repr (← readSpec f)).pretty
    return 0
  | ["summary", f] =>
    let sp ← readSpec f
    IO.println s!"{sp.name}: {sp.states.length} states, {sp.ops.length} ops, {sp.invs.length} invariants"
    for o in sp.ops do IO.println s!"  op {o.name} {o.params.length} params {o.body.length} stmts"
    for i in sp.invs do IO.println s!"  inv {i.name} kind {i.kind}"
    return 0
  | ["replay", f] =>
    let sp ← readSpec f
    let input ← (← IO.getStdin).readToEnd
    report sp (← replay sp (input.splitOn "\n") {} true)
  | ["lean", f, name, sha] =>
    let sp ← readSpec f
    let body := "\n".intercalate (((repr sp).pretty 100).splitOn "\n" |>.map ("  " ++ ·))
    let lines := [
      "/-",
      s!"  Generated by scripts/ledger-specs.sh (ledgerlean lean {f} {name} SHA256): the",
      s!"  parser bridge's AST of the spec whose sha256 is {name}.sha256. Do not edit.",
      "-/",
      "import Ledger.Syntax",
      "",
      "namespace Ledger.Specs",
      "",
      s!"def {name}.source : String := \"{f}\"",
      s!"def {name}.sha256 : String := \"{sha}\"",
      "",
      s!"def {name} : Spec :=",
      body,
      "",
      "end Ledger.Specs"]
    IO.println ("\n".intercalate lines)
    return 0
  | ["gen", f, seed, n] =>
    let sp ← readSpec f
    IO.print (Gen.commands sp seed.toNat! n.toNat!)
    return 0
  | ["check", f, cmds, outs] =>
    let sp ← readSpec f
    let cs := (← IO.FS.readFile cmds).splitOn "\n"
    let os := ((← IO.FS.readFile outs).splitOn "\n").filter (· ≠ "")
    report sp (← replay sp (Gen.merge cs os) {} false)
  | _ =>
    IO.eprintln "usage: ledgerlean summary|ast FILE | replay FILE < transcript | gen FILE SEED N | check FILE CMDS OUTS"
    return 2

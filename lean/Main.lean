import Tl0.Parse
import Tl0.Print
import Tl0.Gen
import Tl0.Diff
import Tl0.Mutate
import Tl0.Coverage
import Tl0.Focus
import Tl0.RealCode

open Tl0

def usage : String :=
  "usage: tl0lean run FILE            evaluate a core tl0 program; print its outcome\n" ++
  "       tl0lean ast FILE            print its Lean AST (Tl0.Program)\n" ++
  "       tl0lean gen SEED            print the generated program for SEED\n" ++
  "       tl0lean coverage N SEED [--calldepth] [--focused=N]  report emitted source forms\n" ++
  "       tl0lean mutant CORPUS.tl SEED  print the mutant harness for SEED\n" ++
  "       tl0lean realcode TL0C PER SEED OUT [--opts=all|core|rotate|none] [--checked] [--list] [--min=CHECKS] [CORPUS.tl ...]\n" ++
  "                                   run whole unmutated src-tl functions with edge/aliasing inputs vs Lean & tl0c opt levels\n" ++
  "       tl0lean fuzz TL0C N SEED OUT [--calldepth] [--min=CHECKS] [--focused=N] [--realcode=N] [--opts=all|core|rotate|none] [--regression=FILE] [CORPUS.tl ...]\n" ++
  "                                   N programs from SEED (grammar), focused, real-code, and mutants of\n" ++
  "                                   CORPUS functions; divergences minimised into OUT\n"

def showOutcome (o : Outcome) : String :=
  s!"{repr o.halt}\nstdout {Diff.hex o.stdout}"

/-- The arena base native code gets with ASLR off. -/
def probeArena (tl0c dir : String) : IO Nat := do
  let src := "@legacy;\nvar ob: [u8; 8];\nfn main() -> u64 { let p = arena_alloc(8); let j = 0; " ++
    "while j < 8 fuel 8 { ob[j] = (p >> (8 * j)) & 255; j = j + 1; } write(1, ob, 0, 8); return 0; }\n"
  let n ← Diff.runNative tl0c dir src
  if n.stdout.length != 8 then throw (IO.userError s!"arena probe failed: {repr n.rejected} {n.status}")
  return (List.range 8).foldl (fun acc k => acc + n.stdout[k]!.toNat * 256 ^ k) 0

structure Stats where
  total : Nat := 0
  agree : Nat := 0
  ub : Nat := 0
  gas : Nat := 0
  rejected : Nat := 0
  diverge : Nat := 0
  rejects : List (String × Nat) := []
  ubs : List (String × Nat) := []
  keys : List (String × Nat) := []
  kinds : List (String × Nat) := []
  bytes : Nat := 0

def bump (xs : List (String × Nat)) (k : String) : List (String × Nat) :=
  if xs.any (·.1 == k) then xs.map fun (a, n) => if a == k then (a, n + 1) else (a, n) else xs ++ [(k, 1)]

def countOf (xs : List (String × Nat)) (k : String) : Nat := (xs.lookup k).getD 0

def firstLine (s : String) : String := ((s.splitOn "\n").headD "").take 120 |>.toString

def record (cfg : Diff.Cfg) (out : String) (st : Stats) (label : String) (p : Program)
    (v : Diff.Verdict) (budget : Nat := 3000) (offset : Nat := 0) : IO Stats := do
  let st := { st with total := st.total + 1 }
  match v with
  | .agree k b => return { st with agree := st.agree + 1, kinds := bump st.kinds k, bytes := st.bytes + b }
  | .ub why => return { st with ub := st.ub + 1, ubs := bump st.ubs (firstLine why) }
  | .gas => return { st with gas := st.gas + 1 }
  | .rejected m => return { st with rejected := st.rejected + 1, rejects := bump st.rejects (firstLine m) }
  | .diverge key _ =>
    let n := countOf st.keys key
    let st := { st with diverge := st.diverge + 1, keys := bump st.keys key }
    if n < 3 then
      let small ← Diff.minimise cfg p key budget
      let (v2, src2) ← Diff.check cfg small
      let d2 := match v2 with | .diverge _ d => d | _ => "(no longer diverges)"
      let idx := offset + st.diverge
      let hdr := s!"// divergence {idx}: {key}\n// from {label}\n" ++
        String.join ((d2.splitOn "\n").map (s!"// " ++ · ++ "\n"))
      IO.FS.writeFile s!"{out}/div{idx}.tl" (hdr ++ src2)
      IO.FS.writeFile s!"{out}/div{idx}.orig.tl" (Print.program p)
      IO.println s!"DIVERGE {idx} {label}: {key} -> {out}/div{idx}.tl"
      (← IO.getStdout).flush
    return st

def recordRaw (out : String) (st : Stats) (label : String) (src : String)
    (v : Diff.Verdict) (offset : Nat := 0) : IO Stats := do
  let st := { st with total := st.total + 1 }
  match v with
  | .agree k b => return { st with agree := st.agree + 1, kinds := bump st.kinds k, bytes := st.bytes + b }
  | .ub why => return { st with ub := st.ub + 1, ubs := bump st.ubs (firstLine why) }
  | .gas => return { st with gas := st.gas + 1 }
  | .rejected m => return { st with rejected := st.rejected + 1, rejects := bump st.rejects (firstLine m) }
  | .diverge key d =>
    let n := countOf st.keys key
    let st := { st with diverge := st.diverge + 1, keys := bump st.keys key }
    if n < 3 then
      let idx := offset + st.diverge
      let hdr := s!"// divergence {idx}: {key}\n// from {label}\n" ++
        String.join ((d.splitOn "\n").map (s!"// " ++ · ++ "\n"))
      IO.FS.writeFile s!"{out}/div{idx}.tl" (hdr ++ src)
      IO.println s!"DIVERGE {idx} {label}: {key} -> {out}/div{idx}.tl"
      (← IO.getStdout).flush
    return st

def summary (st : Stats) : String :=
  s!"programs {st.total}: agree {st.agree}, diverge {st.diverge}, ub (not compared) {st.ub}, " ++
  s!"gas {st.gas}, rejected by tl0c {st.rejected}\n" ++
  s!"  agreeing runs ended: {st.kinds}; {st.bytes} bytes of output compared\n" ++
  String.join (st.keys.map fun (k, n) => s!"  diverge {n}: {k}\n") ++
  String.join (st.rejects.map fun (k, n) => s!"  rejected {n}: {k}\n") ++
  String.join (st.ubs.map fun (k, n) => s!"  ub {n}: {k}\n")

def natFlag (args : List String) (flag : String) (fallback : Nat) : Nat :=
  ((args.find? (·.startsWith flag)).bind fun a => (a.drop flag.length).toString.toNat?).getD fallback

def strFlag (args : List String) (flag : String) (fallback : String) : String :=
  ((args.find? (·.startsWith flag)).map fun a => (a.drop flag.length).toString).getD fallback

def optsForStep (mode : String) (step : Nat) : List String :=
  match mode with
  | "all" => Diff.allOptProfiles
  | "core" => Diff.coreOptProfiles
  | "rotate" =>
    let toggle := Diff.passToggles[step % Diff.passToggles.length]!
    ["TL_OPT=0", toggle]
  | _ => []

def readConcat (path : String) : IO String := do
  let mut src := ""
  for f in path.splitOn "+" do
    src := src ++ (← IO.FS.readFile f) ++ "\n"
  return src

def realcode (tl0c : String) (per seed : Nat) (out : String) (args : List String) : IO UInt32 := do
  let listOnly := args.contains "--list"
  let checked := args.contains "--checked"
  let optMode := strFlag args "--opts=" "rotate"
  let budget := natFlag args "--min=" 2000
  let gasLim := natFlag args "--gas=" 5000000
  let corpus := args.filter (!·.startsWith "--")
  let mut totalUnique : List String := []
  if listOnly then
    for entry in corpus do
      let (path, target) := match entry.splitOn "#" with
        | [p, t] => (p, some t)
        | _ => (entry, none)
      let src ← readConcat path
      match RealCode.loadCorpus src with
      | .error e => IO.println s!"realcode {path}: ERROR {e}"
      | .ok c =>
        let ts := match target with
          | some t => c.targets.filter (· == t)
          | none => c.targets
        for t in ts do
          unless totalUnique.contains t do totalUnique := t :: totalUnique
        IO.println s!"realcode {path}: {c.fns.length} core fns, {ts.length} real targets (unique total {totalUnique.length})"
    IO.println s!"TOTAL unique runnable real src-tl functions: {totalUnique.length}"
    return 0
  IO.FS.createDirAll out
  let dir := s!"{out}/work"
  IO.FS.createDirAll dir
  let base ← probeArena tl0c dir
  IO.println s!"arena base (ASLR off): {base} (opts={optMode}, checked={checked})"
  (← IO.getStdout).flush
  let mut st : Stats := {}
  let mut ranTargets : List String := []
  let mut agreedTargets : List String := []
  let mut stepIdx : Nat := 0
  for entry in corpus do
    let (path, target) := match entry.splitOn "#" with
      | [p, t] => (p, some t)
      | _ => (entry, none)
    let src ← readConcat path
    match RealCode.loadCorpus src with
    | .error e => IO.println s!"realcode {path}: ERROR {e}"
    | .ok c =>
      let ts := match target with
        | some t => c.targets.filter (· == t)
        | none => c.targets
      if target.isSome && ts.isEmpty then
        IO.eprintln s!"realcode {entry}: no callable target"; return 1
      for t in ts do
        unless totalUnique.contains t do totalUnique := t :: totalUnique
      IO.println s!"realcode {path}: {c.fns.length} core fns, {ts.length} real targets"
      (← IO.getStdout).flush
      if ts.isEmpty then continue
      for t in ts do
        if ranTargets.contains t then continue
        ranTargets := t :: ranTargets
        for k in [0:per] do
          let s := seed + stepIdx * 997 + k * 31
          let prof := some ((seed + k) % 8)
          let curOpts := optsForStep optMode stepIdx
          let cfg : Diff.Cfg := { tl0c, dir, arenaBase := base, gas := gasLim, opts := curOpts }
          if checked then
            match RealCode.checkedSource src c t s.toUInt64 prof with
            | none => pure ()
            | some csrc =>
              let v ← Diff.checkSourceOpts cfg csrc curOpts (allowOptOnUb := false) (preChecked := true)
              if match v with | .agree .. => true | _ => false then
                unless agreedTargets.contains t do agreedTargets := t :: agreedTargets
              st ← recordRaw out st s!"checked {path}::{t} prof={(seed + k) % 8} seed={s} opts={curOpts}" csrc v
          else
            let p := RealCode.harness c t s.toUInt64 prof
            let (v, _) ← Diff.check cfg p
            if match v with | .agree .. => true | _ => false then
              unless agreedTargets.contains t do agreedTargets := t :: agreedTargets
            st ← record cfg out st s!"realcode {path}::{t} prof={(seed + k) % 8} seed={s} opts={curOpts}" p v budget
          stepIdx := stepIdx + 1
          if st.total % 200 == 0 then
            IO.println s!"[{st.total}] {firstLine (summary st)} (agreed_fns={agreedTargets.length}/{ranTargets.length})"
            (← IO.getStdout).flush
  IO.println s!"realcode: {summary st}"
  IO.println s!"realcode functions: {totalUnique.length} loadable, {ranTargets.length} executed, {agreedTargets.length} agreed"
  return if st.diverge == 0 then 0 else 1

def fuzz (tl0c : String) (count seed : Nat) (out : String) (args : List String) : IO UInt32 := do
  let cd := args.contains "--calldepth"
  let budget := natFlag args "--min=" 3000
  let focused := natFlag args "--focused=" 0
  let realPer := natFlag args "--realcode=" 0
  let optMode := strFlag args "--opts=" "none"
  let corpus := args.filter (!·.startsWith "--")
  IO.FS.createDirAll out
  let dir := s!"{out}/work"
  IO.FS.createDirAll dir
  let base ← probeArena tl0c dir
  IO.println s!"arena base (ASLR off): {base}"
  (← IO.getStdout).flush
  let cfg : Diff.Cfg := { tl0c, dir, arenaBase := base, opts := optsForStep optMode 0 }
  for flag in args.filter (·.startsWith "--regression=") do
    let file := (flag.drop "--regression=".length).toString
    let v ← Diff.checkSource cfg (← IO.FS.readFile file)
    match v with
    | .agree k b => IO.println s!"regression {file}: agree ({k}, {b} bytes)"
    | _ => IO.eprintln s!"regression {file}: {repr v}"; return 1
  let mut st : Stats := {}
  for i in [0:count] do
    let s := seed + i
    let p := Gen.program s.toUInt64 cd
    let cfgI := { cfg with opts := optsForStep optMode i }
    let (v, _) ← Diff.check cfgI p
    st ← record cfgI out st s!"grammar seed {s}" p v budget
    if (i + 1) % 500 == 0 then
      IO.println s!"[{i + 1}] {firstLine (summary st)}"
      (← IO.getStdout).flush
  let gram := st
  let mut fst : Stats := {}
  for i in [0:focused] do
    let p := Focus.program (seed + i)
    let cfgI := { cfg with opts := optsForStep optMode i }
    let (v, _) ← Diff.check cfgI p
    fst ← record cfgI out fst s!"focused seed {seed + i}" p v budget gram.diverge
  -- real-code unmutated functions with edge/aliasing inputs and opt-level checks
  let mut rst : Stats := {}
  let mut rTargets : List String := []
  let mut rAgreed : List String := []
  if realPer > 0 then
    let mut step := 0
    for entry in corpus do
      let (path, target) := match entry.splitOn "#" with
        | [p, t] => (p, some t)
        | _ => (entry, none)
      let src ← readConcat path
      match RealCode.loadCorpus src with
      | .error e => IO.println s!"realcode {path}: {e}"
      | .ok c =>
        let ts := match target with
          | some t => c.targets.filter (· == t)
          | none => c.targets
        IO.println s!"realcode {path}: {c.fns.length} core fns, {ts.length} targets"
        (← IO.getStdout).flush
        if ts.isEmpty then continue
        for i in [0:realPer] do
          let t := ts[(seed + i) % ts.length]!
          unless rTargets.contains t do rTargets := t :: rTargets
          let s := seed + 2000000 + step
          let cfgI := { cfg with gas := 500, opts := optsForStep (if optMode == "none" then "rotate" else optMode) step }
          let p := RealCode.harness c t s.toUInt64 (some (i % 8))
          let (v, _) ← Diff.check cfgI p
          if match v with | .agree .. => true | _ => false then
            unless rAgreed.contains t do rAgreed := t :: rAgreed
          rst ← record cfgI out rst s!"realcode {path}::{t} seed {s}" p v budget (gram.diverge + fst.diverge)
          step := step + 1
  -- mutants of real functions
  let mut mst : Stats := {}
  for entry in corpus do
    let (path, target) := match entry.splitOn "#" with
      | [p, t] => (p, some t)
      | _ => (entry, none)
    let src ← readConcat path
    match Mutate.corpus src with
    | .error e => IO.println s!"corpus {path}: {e}"
    | .ok c =>
      let c := match target with
        | some t => { c with targets := c.targets.filter (· == t) }
        | none => c
      if target.isSome && c.targets.isEmpty then
        IO.eprintln s!"corpus {entry}: no callable target"; return 1
      IO.println s!"corpus {path}: {c.fns.length} core functions, {c.targets.length} targets"
      (← IO.getStdout).flush
      if c.targets.isEmpty then continue
      let per := count / 4 / corpus.length
      for i in [0:per] do
        let s := seed + 1000000 + i
        let p := Mutate.mutant c s.toUInt64
        let (v, _) ← Diff.check cfg p
        mst ← record cfg out mst s!"{path} mutant seed {s}" p v budget (gram.diverge + fst.diverge + rst.diverge)
  IO.println s!"grammar: {summary gram}"
  (← IO.getStdout).flush
  if focused > 0 then IO.println s!"focused: {summary fst}"
  if realPer > 0 then
    IO.println s!"realcode: {summary rst}  targets exercised: {rTargets.length}, agreed: {rAgreed.length}"
  IO.println s!"mutants: {summary mst}"
  return if gram.diverge + fst.diverge + rst.diverge + mst.diverge == 0 && gram.agree == gram.total && fst.agree == fst.total then 0 else 1

def coverage (count seed : Nat) (args : List String) : IO UInt32 := do
  let mut seen : List String := []
  for i in [0:count] do
    let p := Gen.program (seed + i).toUInt64 (args.contains "--calldepth")
    for f in Coverage.sourceForms p do
      unless seen.contains f do seen := f :: seen
  for i in [0:natFlag args "--focused=" 0] do
    for f in Coverage.sourceForms (Focus.program (seed + i)) do
      unless seen.contains f do seen := f :: seen
  let missing := Coverage.forms.filter (!seen.contains ·)
  IO.println s!"source forms {Coverage.forms.length - missing.length}/{Coverage.forms.length}"
  IO.println s!"missing: {", ".intercalate missing}"
  return 0

def main (args : List String) : IO UInt32 := do
  match args with
  | ["run", f] =>
    match Parse.program (← IO.FS.readFile f) with
    | .error e => IO.eprintln e; return 2
    | .ok p => IO.println (showOutcome (run p)); return 0
  | ["ast", f] =>
    match Parse.program (← IO.FS.readFile f) with
    | .error e => IO.eprintln e; return 2
    | .ok p => IO.println (toString (repr p)); return 0
  | ["mutant", f, s] =>
    match Mutate.corpus (← IO.FS.readFile f) with
    | .error e => IO.eprintln e; return 2
    | .ok c => IO.print (Print.program (Mutate.mutant c s.toNat!.toUInt64)); return 0
  | ["gen", s] => IO.print (Print.program (Gen.program s.toNat!.toUInt64)); return 0
  | "coverage" :: n :: s :: flags => coverage n.toNat! s.toNat! flags
  | "realcode" :: tl0c :: per :: s :: out :: rest => realcode tl0c per.toNat! s.toNat! out rest
  | "fuzz" :: tl0c :: n :: s :: out :: corpus => fuzz tl0c n.toNat! s.toNat! out corpus
  | _ => IO.eprint usage; return 2

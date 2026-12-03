/-
  The differential driver: one program through this semantics and through
  tl0c's native ELF (run with ASLR off, so the arena's mmap address is
  fixed and this semantics uses the same base), compared on how it ends
  and every byte it writes — and optionally across tl0c's optimization
  levels (TL_OPT=0/1/2) and per-pass toggles (TL_OPT_OFF=...). A divergence
  is minimised by greedy shrinking (drop a statement, splice a branch or
  loop body, replace an expression by an operand or a small number) while
  it diverges the same way.
-/
import Tl0.Semantics
import Tl0.Parse
import Tl0.Print

namespace Tl0.Diff

structure Native where
  /-- tl0c's message when it rejected the program -/
  rejected : Option String := none
  /-- exit status (0-255), 1000 + signal (1004 a trap's SIGILL), 2000 on timeout -/
  status : Nat := 0
  stdout : List (BitVec 8) := []

/-- All tl0c optimization ablation profiles besides the default (TL_OPT=2). -/
def allOptProfiles : List String :=
  ["TL_OPT=0", "TL_OPT=1",
   "TL_OPT_OFF=facts", "TL_OPT_OFF=ranges", "TL_OPT_OFF=depth",
   "TL_OPT_OFF=ra", "TL_OPT_OFF=regs", "TL_OPT_OFF=inline",
   "TL_OPT_OFF=cse", "TL_OPT_OFF=isel", "TL_OPT_OFF=cold"]

/-- Fast core optimization comparison: TL_OPT=0 (all passes off) and TL_OPT=1 (proof passes off). -/
def coreOptProfiles : List String :=
  ["TL_OPT=0", "TL_OPT=1"]

/-- Individual pass toggles for pinpointing an optimization-specific miscompile. -/
def passToggles : List String :=
  ["TL_OPT_OFF=facts", "TL_OPT_OFF=ranges", "TL_OPT_OFF=depth",
   "TL_OPT_OFF=ra", "TL_OPT_OFF=regs", "TL_OPT_OFF=inline",
   "TL_OPT_OFF=cse", "TL_OPT_OFF=isel", "TL_OPT_OFF=cold"]

/-- The harness itself could not start a process (the host's process or
thread limit), as against tl0c or the program failing. -/
def forkFailed (msg : String) : Bool :=
  ["Cannot fork", "Resource temporarily unavailable", "resource exhausted", "fork: retry"].any
    fun m => (msg.splitOn m).length > 1

/-- sh -c cmd, started again while the host cannot spawn it. -/
def sh (cmd : String) (args : Array String := #[]) : IO IO.Process.Output := do
  let spec : IO.Process.SpawnArgs := { cmd := "sh", args := #["-c", cmd, "sh"] ++ args }
  for k in [0:30] do
    try return ← IO.Process.output spec
    catch e => if forkFailed (toString e) then IO.sleep (UInt32.ofNat (100 * (k + 1))) else throw e
  IO.Process.output spec

/-- Compile src with tl0c (build0) under optional env (e.g. "TL_OPT=0") and run it, once. -/
def runNative1Env (tl0c dir src env : String) : IO (Native × Bool) := do
  IO.FS.writeFile s!"{dir}/p.tl" (src ++ "\n\x1c")
  let buildCmd :=
    if env.isEmpty then "\"$1\" build0 < \"$2/p.tl\" > \"$2/p.elf\""
    else s!"env {env} \"$1\" build0 < \"$2/p.tl\" > \"$2/p.elf\""
  let c ← sh buildCmd #[tl0c, dir]
  if c.exitCode != 0 then
    let m := (c.stderr ++ c.stdout).trimAscii.toString
    return ({ rejected := some (m.take 300 |>.toString) }, forkFailed m)
  -- python3 tells a signal (a negative returncode) from an exit status of 128 or more
  let r ← sh ("chmod +x \"$1/p.elf\"; python3 -I -c 'import subprocess, sys\n" ++
    "try:\n r = subprocess.run([\"setarch\", \"x86_64\", \"-R\", sys.argv[1]], stdout=open(sys.argv[2], \"wb\"), " ++
    "stderr=subprocess.DEVNULL, timeout=5).returncode\n" ++
    "except subprocess.TimeoutExpired:\n r = 2000\n" ++
    "print(r if r >= 0 else 1000 - r)' \"$1/p.elf\" \"$1/p.out\"") #[dir]
  -- no status printed: the wrapper never ran the program (or setarch could not exec it)
  match r.stdout.trimAscii.toString.toNat? with
  | none => return ({ rejected := some s!"harness: {r.stderr.trimAscii.toString.take 200}" }, true)
  | some status =>
    let out ← IO.FS.readBinFile s!"{dir}/p.out"
    return ({ status, stdout := out.toList.map fun b => BitVec.ofNat 8 b.toNat }, false)

/-- Compile src with tl0c (build0) in dir and run it, once. -/
def runNative1 (tl0c dir src : String) : IO (Native × Bool) :=
  runNative1Env tl0c dir src ""

/-- runNative1Env, again while the harness could not fork (at most 20 tries,
backing off): a crowded host is not a divergence. -/
def runNativeEnv (tl0c dir src env : String) : IO Native := do
  let mut last : Native := {}
  for k in [0:20] do
    let (n, retry) ← runNative1Env tl0c dir src env
    if !retry then return n
    last := n
    IO.sleep (UInt32.ofNat (200 * (k + 1)))
  return { last with rejected := some s!"harness: {last.rejected.getD ""}" }

def runNative (tl0c dir src : String) : IO Native :=
  runNativeEnv tl0c dir src ""

inductive Verdict where
  /-- how it ended (exit, or the trap's kind) and how many bytes it wrote -/
  | agree (kind : String) (bytes : Nat)
  | ub (why : String)
  | gas
  | rejected (msg : String)
  | diverge (key : String) (detail : String)
  deriving Repr, Inhabited

def Halt.kind : Halt → String
  | .exit _ => "exit" | .trap t => s!"trap {repr t}" | .ub _ => "ub" | .gas => "gas"

def hex (bs : List (BitVec 8)) : String :=
  String.join (bs.map fun b =>
    let n := b.toNat
    let d := fun k => if k < 10 then Char.ofNat (48 + k) else Char.ofNat (87 + k)
    String.ofList [d (n / 16), d (n % 16)])

def nativeKind (st : Nat) : String :=
  if st == 1004 then "SIGILL" else if st == 2000 then "timeout"
  else if st > 1000 then s!"signal {st - 1000}" else "exit"

def classify (o : Outcome) (n : Native) : Verdict :=
  match n.rejected with
  | some m => .rejected m
  | none =>
    match o.halt with
    | .ub why => .ub why
    | .gas => .gas
    | h =>
      let want := match h with | .exit c => c.toNat % 256 | _ => 1004
      let so := o.stdout
      let nk := nativeKind n.status
      if want == n.status && so == n.stdout then .agree (Halt.kind h) so.length
      else
        let key := s!"lean {Halt.kind h} / native {nk}" ++ (if so == n.stdout then "" else " / stdout")
        let detail := s!"lean: {repr h}, stdout {so.length} bytes {hex (so.take 64)}\n" ++
          s!"native: status {n.status}, stdout {n.stdout.length} bytes {hex (n.stdout.take 64)}"
        .diverge key detail

/-- Compare default native run n0 against an optimization-toggled native run n1. -/
def classifyOpt (opt : String) (n0 n1 : Native) : Option Verdict :=
  match n0.rejected, n1.rejected with
  | none, none =>
    if n0.status == n1.status && n0.stdout == n1.stdout then none
    else
      let key := s!"opt({opt}): default {nativeKind n0.status} vs {nativeKind n1.status}" ++
        (if n0.stdout == n1.stdout then "" else " / stdout")
      let detail :=
        s!"default(TL_OPT=2): status {n0.status}, stdout {n0.stdout.length} bytes {hex (n0.stdout.take 64)}\n" ++
        s!"{opt}: status {n1.status}, stdout {n1.stdout.length} bytes {hex (n1.stdout.take 64)}"
      some (.diverge key detail)
  | none, some m =>
    some (.diverge s!"opt({opt}): default ok / {opt} rejected" s!"{opt} rejected: {m}")
  | some m, none =>
    some (.diverge s!"opt({opt}): default rejected / {opt} ok" s!"default rejected: {m}")
  | some _, some _ => none

structure Cfg where
  tl0c : String
  dir : String
  arenaBase : Nat
  gas : Nat := 50000000
  /-- Additional tl0c optimization env profiles to compare against default and Lean. -/
  opts : List String := []

/-- Compare the exact text against Lean and default tl0c, plus any configured opt profiles. -/
def checkSourceOpts (cfg : Cfg) (src : String) (opts : List String) (allowOptOnUb : Bool := false) (preChecked : Bool := false) : IO Verdict := do
  let leanRes : Except String Outcome :=
    match Parse.program src with
    | .error e => .error e
    | .ok p' =>
      let E := Env.ofProgram p' cfg.arenaBase
      .ok (runWith E cfg.gas E.initState)
  if !allowOptOnUb then
    match leanRes with
    | .ok o => match o.halt with | .gas => return .gas | _ => pure ()
    | _ => pure ()
  let n0 ← runNativeEnv cfg.tl0c cfg.dir src ""
  let baseVerdict :=
    match leanRes with
    | .error e => Verdict.ub s!"parse: {e}"
    | .ok o => classify o n0
  let preTrap := preChecked && n0.status == 1004 && match baseVerdict with
    | .diverge k _ => k.startsWith "lean exit / native SIGILL"
    | _ => false
  let baseVerdict := if preTrap then Verdict.ub "checked @pre entry guard" else baseVerdict
  match baseVerdict with
  | .diverge k d => return .diverge k d
  | .rejected m => return .rejected m
  | _ =>
    let leanDefined := match baseVerdict with | .agree .. => true | _ => false
    if !leanDefined && !allowOptOnUb && !preTrap then
      return baseVerdict
    for opt in opts do
      let n1 ← runNativeEnv cfg.tl0c cfg.dir src opt
      match classifyOpt opt n0 n1 with
      | some (.diverge k d) =>
        let mut extra := ""
        if opt == "TL_OPT=0" || opt == "TL_OPT=1" then
          let mut hits : Array String := #[]
          for t in passToggles do
            let nt ← runNativeEnv cfg.tl0c cfg.dir src t
            if nt.status != n0.status || nt.stdout != n0.stdout || nt.rejected.isSome != n0.rejected.isSome then
              hits := hits.push t
          extra := s!"\nbisect pass toggles differing from default: {hits.toList}"
        let leanNote := match leanRes with
          | .ok o => s!"\nlean: {repr o.halt}, stdout {o.stdout.length} bytes {hex (o.stdout.take 64)}"
          | .error e => s!"\nlean parse: {e}"
        return .diverge k (d ++ leanNote ++ extra)
      | _ => pure ()
    return baseVerdict

/-- Compare the exact text: reprinting would erase source-level regression cases. -/
def checkSource (cfg : Cfg) (src : String) : IO Verdict :=
  checkSourceOpts cfg src cfg.opts

def check (cfg : Cfg) (p : Program) : IO (Verdict × String) := do
  let src := Print.program p
  return (← checkSource cfg src, src)

/-! Shrinking -/

mutual
partial def shrinkExpr : Expr → List Expr
  | .num v => if v.toNat > 1 then [.num 0, .num 1] else []
  | .var _ => [.num 0]
  | .index g i => [.num 0] ++ (shrinkExpr i).map (.index g ·)
  | .bin op a b => [a, b, .num 0] ++ (shrinkExpr a).map (.bin op · b) ++ (shrinkExpr b).map (.bin op a ·)
  | .lnot a => [a, .num 0] ++ (shrinkExpr a).map .lnot
  | .call f args => [.num 0] ++ (shrinkList args).map (.call f ·)
  | .intr i args =>
    -- a parser form's operands are addresses or indexes: shrink inside them only
    (if i.isForm then [] else args) ++ [.num 0] ++ (shrinkList args).map (.intr i ·)
  | .write .. => [.num 0]
  | .addr _ => []

partial def shrinkList : List Expr → List (List Expr)
  | [] => []
  | e :: es => (shrinkExpr e).map (· :: es) ++ (shrinkList es).map (e :: ·)
end

mutual
partial def shrinkStmt : Stmt → List (List Stmt)
  | .decl x e => (shrinkExpr e).map fun e => [.decl x e]
  | .assign x e => (shrinkExpr e).map fun e => [.assign x e]
  | .store g i e => (shrinkExpr i).map (fun i => [.store g i e]) ++ (shrinkExpr e).map fun e => [.store g i e]
  | .expr e => (shrinkExpr e).map fun e => [.expr e]
  | .ite c t f => [t, f] ++ (shrinkExpr c).map (fun c => [.ite c t f]) ++
      (shrinkStmts t).map (fun t => [.ite c t f]) ++ (shrinkStmts f).map fun f => [.ite c t f]
  | .while c n b => [b] ++ (shrinkExpr c).map (fun c => [.while c n b]) ++
      (shrinkStmts b).map (fun b => [.while c n b]) ++ (if n > 0 then [[.while c (n - 1) b]] else [])
  | .ret (some e) => (shrinkExpr e).map fun e => [.ret (some e)]
  | _ => []

partial def shrinkStmts : List Stmt → List (List Stmt)
  | [] => []
  | s :: ss => [ss] ++ (shrinkStmt s).map (· ++ ss) ++ (shrinkStmts ss).map (s :: ·)
end

def shrinkProgram (p : Program) : List Program :=
  let fnVariants := (List.range p.fns.length).flatMap fun k =>
    let f := p.fns[k]!
    (shrinkStmts f.body).map fun b => { p with fns := p.fns.set k { f with body := b } }
  let dropFns := (List.range p.fns.length).map fun k => { p with fns := p.fns.eraseIdx k }
  dropFns ++ fnVariants

def size (p : Program) : Nat := (Print.program p).length

/-- Greedy shrinking while the verdict keeps the same key; at most budget checks. -/
partial def minimise (cfg : Cfg) (p : Program) (key : String) (budget : Nat := 3000) : IO Program := do
  let mut cur := p
  let mut left := budget
  let mut progress := true
  while progress && left > 0 do
    progress := false
    for q in shrinkProgram cur do
      if left == 0 then break
      if size q ≥ size cur then continue
      left := left - 1
      let (v, _) ← check cfg q
      match v with
      | .diverge k _ =>
        if k == key then
          cur := q
          progress := true
          break
      | _ => pure ()
  return cur

end Tl0.Diff

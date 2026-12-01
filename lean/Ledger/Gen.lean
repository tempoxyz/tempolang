/-
  Random commands for the differential fuzzer: environment writes (x lines:
  any cell of any state, so roles are granted and balances funded) and ops
  (o lines, drivers/interp.tl's cmd_op format: each value parameter as 4
  limbs, an array as its length then its elements), from a SplitMix64 seed.
  Addresses and keys come from a small pool (0, 1, 2, 3, the spec's
  constants), so aliasing is common; amounts from edge values and small
  numbers.
-/
import Ledger.Syntax

namespace Ledger.Gen

structure Rng where
  s : UInt64

def Rng.next (r : Rng) : UInt64 × Rng :=
  let s := r.s + 0x9e3779b97f4a7c15
  let z := (s ^^^ (s >>> 30)) * 0xbf58476d1ce4e5b9
  let z := (z ^^^ (z >>> 27)) * 0x94d049bb133111eb
  (z ^^^ (z >>> 31), ⟨s⟩)

abbrev G := StateM Rng

def rand : G Nat := do
  let (v, r) := (← get).next
  set r
  return v.toNat

def below (n : Nat) : G Nat := do
  if n == 0 then return 0
  return (← rand) % n

def pick {α} [Inhabited α] (xs : List α) : G α := do
  return xs[← below xs.length]!

def limbs (v : Nat) : String :=
  " ".intercalate ((List.range 4).map fun j => toString ((v / 2 ^ (64 * j)) % 2 ^ 64))

/-- Constants of the spec are not in the AST; take every literal its ops use. -/
partial def litsE : Expr → List Nat
  | .lit v => [v]
  | .cell _ a b => litsE a ++ litsE b
  | .add a b | .sub a b | .mul a b | .div a b => litsE a ++ litsE b
  | .ksum _ k => litsE k
  | _ => []

partial def litsS : Stmt → List Nat
  | .require c _ => c.flatMap fun a => litsE a.l ++ litsE a.r
  | .letL _ e => litsE e
  | .assign _ k0 k1 _ e => litsE k0 ++ litsE k1 ++ litsE e
  | .ite c t f => c.flatMap (fun a => litsE a.l ++ litsE a.r) ++ t.flatMap litsS ++ f.flatMap litsS
  | .forIn _ _ b => b.flatMap litsS
  | .walk _ h _ _ b => litsE h ++ b.flatMap litsS

def W160 : Nat := 2 ^ 160
def W64 : Nat := 2 ^ 64

structure Pools where
  addr : List Nat
  b32 : List Nat
  small : List Nat
  amount : List Nat

def pools (sp : Spec) : Pools :=
  let ls := (sp.ops.flatMap fun o => o.body.flatMap litsS).eraseDups
  let addr := ([0, 1, 2, 3] ++ ls.filter (fun v => v < W160)).eraseDups
  let b32 := ([0, 1, 2] ++ ls.filter (fun v => v ≥ W64 && v < W256)).eraseDups
  let small := [0, 1, 2, 3, 4, 5]
  let amount := ([0, 1, 2, 3, 10, 100, 1000, 2001, 2 ^ 64 - 1, 2 ^ 64, 2 ^ 128 - 1, 2 ^ 128, 2 ^ 255, W256 - 1, W256 - 2] ++
    ls.filter (fun v => v < W256)).eraseDups
  { addr, b32, small, amount }

def valueOf (ps : Pools) (ty : Nat) : G Nat := do
  match ty with
  | 0 => pick ps.addr
  | 2 => if (← below 4) != 0 then pick ps.small else (do return (← rand) % W64)
  | 3 => pick ps.b32
  | 4 => do let v ← (if (← below 2) == 0 then pick ps.small else pick ps.amount); return v % W128
  | _ => if (← below 2) == 0 then pick ps.small else pick ps.amount

def keyOf (ps : Pools) : G Nat := do
  match ← below 3 with
  | 0 => pick ps.addr
  | 1 => pick ps.b32
  | _ => pick ps.small

/-- One environment round: random writes to every state's cells. -/
def envRound (sp : Spec) (ps : Pools) : G (List String) := do
  let mut out := []
  for (d, i) in sp.states.zipIdx do
    let n := if d.kind == 0 then 1 else 3
    for _ in List.range n do
      let k0 ← if d.kind ≥ 1 then keyOf ps else pure 0
      let k1 ← if d.kind == 2 then keyOf ps else pure 0
      let v ← if d.isBool then (do return (if (← below 4) == 0 then 0 else 1))
        else if d.u128 then valueOf ps 4
        else if (← below 3) == 0 then pick ps.small else valueOf ps 1
      out := out ++ [s!"x {i} {limbs k0} {limbs k1} {limbs v}"]
  return out

def opLine (sp : Spec) (ps : Pools) : G String := do
  let k ← below sp.ops.length
  let o := sp.ops[k]!
  let mut parts : List String := [s!"o {k}"]
  for p in o.params do
    if p.role == 0 then
      parts := parts ++ [limbs (← valueOf ps p.ty)]
    else if p.role == 1 then
      let n ← below 4
      parts := parts ++ [toString n]
      for _ in List.range n do
        parts := parts ++ [limbs (← valueOf ps p.ty)]
  return " ".intercalate parts

def commands (sp : Spec) (seed n : Nat) : String := Id.run do
  let ps := pools sp
  let prog : G (List String) := do
    let mut out ← envRound sp ps
    for i in List.range n do
      if i % 16 == 15 then out := out ++ (← envRound sp ps)
      if (← below 50) == 0 then out := out ++ ["r"] ++ (← envRound sp ps)
      out := out ++ [← opLine sp ps]
    return out ++ ["d"]
  let (ls, _) := prog.run ⟨UInt64.ofNat seed⟩
  return String.join (ls.map (· ++ "\n"))

/-- gen's commands with tlc run's output lines: each o line followed by its
outcome line, the dump's cell and end lines after the d. -/
def merge (cmds outs : List String) : List String := Id.run do
  let mut res : Array String := #[]
  let mut os := outs
  for c in cmds do
    if c.startsWith "o " then
      res := res.push c
      res := res.push (os.headD "")
      os := os.drop 1
    else if c.startsWith "d" then
      res := res ++ os.toArray
      os := []
    else res := res.push c
  return res.toList

end Ledger.Gen

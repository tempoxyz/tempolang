/-
  The functions lean/Gen0/ proves things about are gen0's current output:
  every constant and function of examples/gen0_tip20_core.tl (which
  lean/Gen0/extract.sh copies out of the node's sources), past the storage
  hosts' one-line stubs, appears verbatim in src-tl/node/pc_lg_tip20_core.tl
  or src-tl/node/pc_lg.tl. A change to gen0's tip20_core output or to the
  word arithmetic fails this file until the extract and the proofs follow.
  Lake does not rebuild this file when only those sources change (it does
  not track include_str), so scripts/ledger-axioms.sh rechecks it, and
  Gen0/Ast.lean's guard, on every run, after comparing the committed extract
  with what extract.sh takes from the sources now.
-/
namespace Gen0

def srcExample : String := include_str "../examples/gen0_tip20_core.tl"
def srcModule : String := include_str "../../src-tl/node/pc_lg_tip20_core.tl"
def srcLib : String := include_str "../../src-tl/node/pc_lg.tl"

/-- The extract's blocks: each const and var line, and each function from its
fn line to its closing brace (a one-line function, a host's stub, is none). -/
def srcBlocks (s : String) : List String := Id.run do
  let mut out : List String := []
  let mut cur : Option String := none
  for l in s.splitOn "\n" do
    match cur with
    | some b =>
      let b := b ++ "\n" ++ l
      if l == "}" then
        out := b :: out
        cur := none
      else cur := some b
    | none =>
      if l.startsWith "const " || l.startsWith "var " then out := l :: out
      else if (l.splitOn "fn ").length > 1 && !(l.endsWith "}") then cur := some l
  return out.reverse

/-- b occurs in s. -/
def occursIn (b s : String) : Bool := (s.splitOn b).length > 1

-- 26 constants, the workspace and 12 functions (lr_set, lr_cmp, lr_add, lr_sub, ws, the six ops and
-- the dispatcher).
#guard (srcBlocks srcExample).length == 39
#guard (srcBlocks srcExample).all fun b => occursIn b srcModule || occursIn b srcLib

end Gen0

/-
  The functions lean/Glue/Validate.lean proves things about are the node's:
  every constant, global and function of examples/glue_validate.tl (which
  lean/Glue/extract-validate.sh copies out of the node's sources), past the
  hosts' one-line stubs, appears verbatim in src-tl/node/pc_tip20.tl,
  src-tl/node/pc.tl, src-tl/node/pc_guard.tl or
  src-tl/node/pc_lg_tip403_registry.tl, and so do the PcStatus and NpRole
  enums. The Fork enum is the source's (src-tl/exec/gas.tl) without its gate
  clause and folded marks, which the core parser does not read: the guard
  checks it lists the same variants in the same order. Lake does not rebuild
  this file when only those sources change (it does not track include_str),
  so scripts/ledger-axioms.sh rechecks it, and Glue/ValidateAst.lean's guard,
  on every run, after comparing the committed extract with what
  extract-validate.sh takes from the sources now.
-/
import Gen0.Src

namespace Glue.V
open Gen0

def srcExample : String := include_str "../examples/glue_validate.tl"
def srcTip20 : String := include_str "../../src-tl/node/pc_tip20.tl"
def srcPc : String := include_str "../../src-tl/node/pc.tl"
def srcSys : String := include_str "../../src-tl/node/pc_sys.tl"
def srcGuard : String := include_str "../../src-tl/node/pc_guard.tl"
def srcReg : String := include_str "../../src-tl/node/pc_lg_tip403_registry.tl"
def srcGas : String := include_str "../../src-tl/exec/gas.tl"

/-- The lines of s from the first one starting with head to the first one after it ending with stop. -/
def block (s head stop : String) : String :=
  let ls := (s.splitOn "\n").dropWhile (fun l => !l.startsWith head)
  let n := (ls.findIdx? (fun l => l.endsWith stop)).getD ls.length
  "\n".intercalate (ls.take (n + 1))

/-- An enum's variant names, in order: what stands before each comma or line end
between its braces, comments and marks after the name dropped. -/
def variants (s : String) : List String :=
  let body := String.intercalate "{" ((s.splitOn "{").drop 1)
  let body := (body.splitOn "}")[0]!
  ((body.splitOn "\n").flatMap fun l => ((l.splitOn "//")[0]!).splitOn ",").filterMap fun w =>
    let w := ((w.trimAscii.toString.splitOn " ")[0]!).trimAscii.toString
    if w.isEmpty then none else some w

-- 4 constants, 7 globals and 6 functions (np_nz20, np_t20_valid_to, np_t20_rto, np_t20_vpol,
-- np_t20_inbound, np_t20_vin).
#guard (srcBlocks srcExample).length == 17
#guard (srcBlocks srcExample).all fun b =>
  occursIn b srcTip20 || occursIn b srcPc || occursIn b srcGuard || occursIn b srcReg
#guard occursIn (block srcExample "enum PcStatus" "}") srcPc
#guard occursIn (block srcExample "enum NpRole" "}") srcSys
#guard variants (block srcExample "enum Fork" "}") == variants (block srcGas "enum Fork" "}")
#guard (variants (block srcGas "enum Fork" "}")).length == 20

end Glue.V

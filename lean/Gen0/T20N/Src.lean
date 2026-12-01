/-
  The functions lean/Gen0/T20N/ proves things about are gen0's current
  output: every constant, global and function of examples/gen0_tip20_node.tl
  (lean/Gen0/extract.sh tip20_node), past the one-line stubs of the calls out
  of the extract (the storage hosts, lr_mul, lr_div, lr_divc), appears
  verbatim in src-tl/node/pc_lg_tip20_node.tl or src-tl/node/pc_lg.tl. Lake
  does not rebuild this file when only those sources change, so
  scripts/ledger-axioms.sh rechecks it on every run.
-/
import Gen0.Src

namespace Gen0.T20N

def srcExample : String := include_str "../../examples/gen0_tip20_node.tl"
def srcModule : String := include_str "../../../src-tl/node/pc_lg_tip20_node.tl"
def srcLib : String := include_str "../../../src-tl/node/pc_lg.tl"

-- 121 constants, the workspace and its flag, and 42 functions (lr_set, lr_copy, lr_cmp, lr_iszero,
-- lr_add, lr_sub, ws, the 34 ops and the dispatcher).
#guard (Gen0.srcBlocks srcExample).length == 165
#guard (Gen0.srcBlocks srcExample).all fun b => Gen0.occursIn b srcModule || Gen0.occursIn b srcLib

end Gen0.T20N

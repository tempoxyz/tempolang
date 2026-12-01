/-
  The functions lean/Gen0/DEX/ proves things about are gen0's current
  output: every constant, global and function of examples/gen0_stablecoin_dex_node.tl
  (lean/Gen0/extract.sh stablecoin_dex_node), past the one-line stubs of the calls out of
  the extract, appears verbatim in src-tl/node/pc_lg_stablecoin_dex_node.tl or
  src-tl/node/pc_lg.tl. Lake does not rebuild this file when only those
  sources change, so scripts/ledger-axioms.sh rechecks it on every run.
-/
import Gen0.Src

namespace Gen0.DEX

def srcExample : String := include_str "../../examples/gen0_stablecoin_dex_node.tl"
def srcModule : String := include_str "../../../src-tl/node/pc_lg_stablecoin_dex_node.tl"
def srcLib : String := include_str "../../../src-tl/node/pc_lg.tl"

-- 133 constants and globals, and 30 functions.
#guard (Gen0.srcBlocks srcExample).length == 163
#guard (Gen0.srcBlocks srcExample).all fun b => Gen0.occursIn b srcModule || Gen0.occursIn b srcLib

end Gen0.DEX

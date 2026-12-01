/-
  The functions lean/Gen0/T403/ proves things about are gen0's current
  output: every constant, global and function of examples/gen0_tip403_registry.tl
  (lean/Gen0/extract.sh tip403_registry), past the one-line stubs of the calls out of
  the extract, appears verbatim in src-tl/node/pc_lg_tip403_registry.tl or
  src-tl/node/pc_lg.tl. Lake does not rebuild this file when only those
  sources change, so scripts/ledger-axioms.sh rechecks it on every run.
-/
import Gen0.Src

namespace Gen0.T403

def srcExample : String := include_str "../../examples/gen0_tip403_registry.tl"
def srcModule : String := include_str "../../../src-tl/node/pc_lg_tip403_registry.tl"
def srcLib : String := include_str "../../../src-tl/node/pc_lg.tl"

-- 98 constants and globals, and 27 functions.
#guard (Gen0.srcBlocks srcExample).length == 125
#guard (Gen0.srcBlocks srcExample).all fun b => Gen0.occursIn b srcModule || Gen0.occursIn b srcLib

end Gen0.T403

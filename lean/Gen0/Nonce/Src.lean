/-
  The functions lean/Gen0/Nonce/ proves things about are gen0's current
  output: every constant, global and function of examples/gen0_nonce.tl
  (lean/Gen0/extract.sh nonce), past the one-line stubs of the calls out of
  the extract, appears verbatim in src-tl/node/pc_lg_nonce.tl or
  src-tl/node/pc_lg.tl. Lake does not rebuild this file when only those
  sources change, so scripts/ledger-axioms.sh rechecks it on every run.
-/
import Gen0.Src

namespace Gen0.Nonce

def srcExample : String := include_str "../../examples/gen0_nonce.tl"
def srcModule : String := include_str "../../../src-tl/node/pc_lg_nonce.tl"
def srcLib : String := include_str "../../../src-tl/node/pc_lg.tl"

-- 30 constants and globals, and 9 functions.
#guard (Gen0.srcBlocks srcExample).length == 39
#guard (Gen0.srcBlocks srcExample).all fun b => Gen0.occursIn b srcModule || Gen0.occursIn b srcLib

end Gen0.Nonce

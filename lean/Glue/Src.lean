/-
  The functions lean/Glue/ proves things about are the node's: every
  constant, workspace and function of examples/glue_consume.tl (which
  lean/Glue/extract.sh copies out of the node's sources), past the hosts'
  one-line stubs, appears verbatim in src-tl/node/pc_tip20.tl,
  src-tl/node/pc.tl, src-tl/exec/word.tl or src-tl/node/handler.tl, and so
  does the PcStatus enum. A change to np_t20_consume or a helper it runs
  fails this file until the extract and the proofs follow. Lake does not
  rebuild this file when only those sources change (it does not track
  include_str), so scripts/ledger-axioms.sh rechecks it, and Glue/Ast.lean's
  guard, on every run, after comparing the committed extract with what
  extract.sh takes from the sources now.
-/
import Gen0.Src

namespace Glue
open Gen0

def srcExample : String := include_str "../examples/glue_consume.tl"
def srcTip20 : String := include_str "../../src-tl/node/pc_tip20.tl"
def srcPc : String := include_str "../../src-tl/node/pc.tl"
def srcWord : String := include_str "../../src-tl/exec/word.tl"
def srcHandler : String := include_str "../../src-tl/node/handler.tl"

/-- The extract's PcStatus enum, from its first line to its closing brace. -/
def srcEnum : String :=
  "enum PcStatus" ++ (((srcExample.splitOn "enum PcStatus")[1]!).splitOn "NotPc, }")[0]! ++ "NotPc, }"

-- 1 constant, 2 workspaces and 19 functions (np_tw, np_tb, w_bswap, w_store4(_s), w_lt(_s), w_gt,
-- w_sub(_s), w_load_be32(_s), w_store_be32(_s), w_from_be(_s), w_to_be, hd_is_max32, np_t20_consume).
#guard (srcBlocks srcExample).length == 22
#guard (srcBlocks srcExample).all fun b =>
  occursIn b srcTip20 || occursIn b srcPc || occursIn b srcWord || occursIn b srcHandler
#guard (srcEnum.splitOn "\n").length == 5 && occursIn srcEnum srcPc

end Glue

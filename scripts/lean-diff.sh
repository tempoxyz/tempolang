#!/bin/sh
# The Lean semantics of tl0 (lean/, Tl0/Semantics.lean) against tl0c's
# native code: N random core-tl0 programs from SEED, focused edge-case
# programs, unmutated real functions from src-tl (exec/word.tl, u256.tl,
# lib/mem.tl, std/, crypto/, rlp.tl, ledger pc_lg_nonce.tl, xe_sys.tl)
# checked across tl0c optimization levels/pass toggles, and mutants.
# Each runs in the Lean evaluator and as the ELF $TL0C builds (with ASLR off,
# so the arena's mmap address is fixed). A divergence is minimised into
# OUT/div<k>.tl.
#
#   scripts/lean-diff.sh [N] [SEED] [OUT]     (defaults 200, 1, a temp dir)
# Set LEAN_DIFF_FOCUSED to override the focused count (default N/4).
# Set LEAN_DIFF_REALCODE to override unmutated real-code calls per corpus (default N/50).
# Set LEAN_DIFF_OPTS to override tl0c opt ablation (default rotate: TL_OPT=0/1 and TL_OPT_OFF=...).
#
# Needs a Lean toolchain (elan; lean/lean-toolchain pins it) on PATH or in
# ~/.elan/bin, and nothing from the network: the Lake project has no
# dependencies. Exit 0 when every compared run agreed.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
n=${1:-200}
seed=${2:-1}
out=${3:-$(mktemp -d "${TMPDIR:-/tmp}/leandiff.XXXXXX")}
tl0c=${TL0C:-$root/seed/tlc}
case $tl0c in /*) ;; *) tl0c=$root/$tl0c ;; esac
PATH=$PATH:$HOME/.elan/bin
command -v lake > /dev/null || { echo "lean-diff: no lake (install elan; lean/lean-toolchain pins the version)" >&2; exit 2; }
(cd "$root/lean" && lake build tl0lean > "$out.build.log" 2>&1) || { tail -n 20 "$out.build.log" >&2; exit 1; }
ulimit -s unlimited 2>/dev/null || :
s=$root/src-tl
exec "$root/lean/.lake/build/bin/tl0lean" fuzz "$tl0c" "$n" "$seed" "$out" \
  "--focused=${LEAN_DIFF_FOCUSED:-$((n / 4))}" \
  "--realcode=${LEAN_DIFF_REALCODE:-$((n / 50))}" \
  "--opts=${LEAN_DIFF_OPTS:-rotate}" \
  "--regression=$root/lean/examples/d2_match_local.tl" \
  "--regression=$root/lean/examples/d3_leaf_inline_depth.tl" \
  "--regression=$root/lean/examples/d4_hoist_inline_depth.tl" \
  "--regression=$root/lean/examples/d5_unique_cse_store.tl" \
  "--regression=$root/lean/examples/d6_bufaddr_layout.tl" \
  "$s/exec/word.tl" "$s/u256.tl" "$s/lib/mem.tl" \
  "$s/lib/mem.tl+$s/std/bytes.tl+$s/std/hex.tl" \
  "$s/crypto/sha256.tl+$s/crypto/hmac_sha256.tl" \
  "$s/crypto/chacha20poly1305.tl" "$s/rlp.tl" \
  "$s/u256.tl+$s/exec/word.tl+$s/node/pc_lg_nonce.tl" \
  "$s/xe/xe_sys.tl#xo_ntcpy"

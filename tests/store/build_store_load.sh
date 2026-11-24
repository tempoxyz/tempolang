#!/bin/sh
# Builds src-tl/drivers/node_store_load.tl (node/store_load.tl over the node's
# state stack, as tests/node/state_full/run.sh builds node_state_full) over
# the disk engine (store/eng.tl and its deps, from node/sources.sh's state
# files). Usage: sh tests/store/build_store_load.sh OUT
set -eu
cd "$(dirname "$0")/../.."
OUT=$1
TLC=tests/store/tlc
S=src-tl
export STATE_FILES=full STORE_LOAD=1
. "$S/node/sources.sh" > /dev/null
T=$S/store
K="$S/crypto/keccak.tl $S/crypto/keccak_f.tl"
TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT
echo 'fn sf_exec_full() -> u64 { return 0; }' > "$TMPD/sf_exec.tl"
# node/iface.tl's if_nohist, which node/state_full.tl reads (f60d20c9): this build links no iface.tl
echo 'var if_nohist: u64;' >> "$TMPD/sf_exec.tl"
# shellcheck disable=SC2154
SF=$(echo " $ST " | sed "s| $S/node/state_full.tl | |; s| $S/node/store_load[_a-z]*.tl | |; s| [^ ]*/sf_exec.tl | $TMPD/sf_exec.tl |")
# shellcheck disable=SC2086
"$TLC" build0 $S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/vectors.tl $K $T/mpt.tl $T/state_root.tl $SF \
  $S/node/state_full.tl $S/node/store_load.tl $S/drivers/node_store_load.tl -o "$OUT"

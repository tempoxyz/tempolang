#!/bin/sh
# Builds src-tl/drivers/node_state_disk.tl over the node's state stack in one
# STATE_FILES mode (full: node/store_load.tl walks the store into the
# tables; disk: node/state_disk.tl opens it), as
# tests/store/build_store_load.sh builds node_store_load.
# Usage: sh tests/node/state_disk/build.sh full|disk OUT
set -eu
cd "$(dirname "$0")/../../.."
MODE=$1
OUT=$2
TLC=tests/store/tlc
S=src-tl
export STATE_FILES=$MODE
# full mode walks the store with node/store_load.tl, which sources.sh links
# (with the engine) only with STORE_LOAD=1
if [ "$MODE" = full ]; then export STORE_LOAD=1; fi
. "$S/node/sources.sh" > /dev/null
T=$S/store
K="$S/crypto/keccak.tl $S/crypto/keccak_f.tl"
TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT
echo 'fn sf_exec_full() -> u64 { return 0; }' > "$TMPD/sf_exec.tl"
# shellcheck disable=SC2154
SF=$(echo " $ST " | sed "s| $S/node/state_full.tl | |; s| $S/node/store_load[_a-z]*.tl | |; s| $S/node/state_disk.tl | |; s| [^ ]*/sf_exec.tl | $TMPD/sf_exec.tl |")
EXTRA=$S/node/store_load.tl
if [ "$MODE" = disk ]; then EXTRA=$S/node/state_disk.tl; fi
# shellcheck disable=SC2086
"$TLC" build0 $S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/vectors.tl $K $T/mpt.tl $T/state_root.tl $SF \
  $S/node/state_full.tl $S/node/state_api.tl $EXTRA $S/drivers/node_state_disk.tl -o "$OUT"

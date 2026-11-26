#!/bin/sh
# Builds src-tl/drivers/node_state_disk.tl over the node's state stack in one
# STATE_FILES mode (full: node/store_load.tl walks the store into the
# tables; disk: node/state_disk.tl opens it), as
# tests/store/build_store_load.sh builds node_store_load.
# disk2: node/state_disk2.tl over datadir v2 (store/v2.tl).
# Usage: sh tests/node/state_disk/build.sh full|disk|disk2 OUT
# SD2H_TEST=1 (disk2): node/state_disk2_hot.tl's resident slots for every
# owner, each answer checked against the store (exit 75 on a difference).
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
# node/iface.tl's if_nohist, which node/state_full.tl reads (f60d20c9): this build links no iface.tl
echo 'var if_nohist: u64;' >> "$TMPD/sf_exec.tl"
# shellcheck disable=SC2154
SF=$(echo " $ST " | sed "s| $T/mpt.tl | |; s| $S/node/state_full.tl | |; s| $S/node/store_load[_a-z]*.tl | |; s| $S/node/state_disk2*.tl | |; s| [^ ]*/sf_exec.tl | $TMPD/sf_exec.tl |")
# eng_kept_fast: blocks the store finalized from a kept root (disk2's one
# root per block; 0 elsewhere)
echo 'fn eng_kept_fast() -> u64 { return 0; }' > "$TMPD/kept0.tl"
EXTRA="$S/node/store_load.tl $TMPD/kept0.tl"
if [ "$MODE" = disk ]; then EXTRA="$S/node/state_disk.tl $TMPD/kept0.tl"; fi
if [ "$MODE" = disk2 ]; then
  # the driver checks the store's root through eng.tl's eng_root
  echo '@span(out, 32) fn eng_root(out: u64) -> u64 { return v2_root(out); }' > "$TMPD/eng_root_v2.tl"
  echo 'fn eng_kept_fast() -> u64 { return v2u_stat(1); }' >> "$TMPD/eng_root_v2.tl"
  # node/import.tl's environment lookup (the driver forks no split mempool
  # reader, so TL_SPLITVAL reads as unset)
  echo 'fn imp_env(key: u64, klen: u64, def: u64) -> u64 { return def; }' >> "$TMPD/eng_root_v2.tl"
  EXTRA="$S/node/state_disk2.tl $TMPD/eng_root_v2.tl"
  if [ "${SD2H_TEST:-0}" = 1 ]; then
    sed 's/^const SD2H_CHECK = 0;/const SD2H_CHECK = 1;/; s/^const SD2H_ANY = 0;/const SD2H_ANY = 1;/' "$S/node/state_disk2_hot.tl" > "$TMPD/state_disk2_hot.tl"
    grep -q '^const SD2H_ANY = 1;' "$TMPD/state_disk2_hot.tl"
    SF=$(echo " $SF " | sed "s| $S/node/state_disk2_hot.tl | $TMPD/state_disk2_hot.tl |")
  fi
fi
# shellcheck disable=SC2086
"$TLC" build0 $S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/vectors.tl $K $T/mpt.tl $T/state_root.tl $SF \
  $S/node/state_full.tl $S/node/state_api.tl $EXTRA $S/drivers/node_state_disk.tl -o "$OUT"

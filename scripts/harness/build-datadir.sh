#!/bin/sh
# Builds the tempolang datadir tool (src-tl/store/drivers/datadir_tool.tl)
# with the seed compiler (tlc build0), over the disk engine
# src-tl/store/eng.tl (kv.tl and trie_db.tl, on a file: store/filedisk.tl,
# store/eng_file.tl).
# Usage: sh scripts/harness/build-datadir.sh [out]   (default target/datadir_tool)
set -eu
cd "$(dirname "$0")/../.."
OUT=${1:-target/datadir_tool}
mkdir -p "$(dirname "$OUT")"
TLC=${TLC:-tests/store/tlc}
S=src-tl
T=$S/store
E="$T/mpt_mem.tl $T/kv_rng.tl $T/filedisk.tl $T/kv.tl $T/trie_db.tl $T/eng.tl $T/eng_layers.tl $T/eng_file.tl"
# shellcheck disable=SC2086
"$TLC" build0 $S/rt.tl $S/crypto/keccak.tl $S/crypto/keccak_f.tl $S/rlp.tl \
  $S/store/mpt.tl $S/store/state_root.tl $E $S/store/datadir.tl $S/store/datadir_import.tl \
  $S/store/drivers/datadir_tool.tl -o "$OUT"

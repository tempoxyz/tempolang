#!/bin/sh
# A forked reader of a store whose owner keeps committing (store/eng.tl
# eng_reader_on, kv.tl kv_reader_on; the split mempool process over a disk
# store, node/state_disk.tl), on a real file: src-tl/tests/eng_reader.tl.
# Per mode, on a fresh file: the owner imports N slots and commits ROUNDS
# blocks (a checkpoint each, so freed pages are reused) while the forked
# reader reads the slots no block writes.
#   0  the reader as the node runs it: every read right, and refreshes
#      happened (it reached reused pages)
#   1  canary, a fork reading the owner's tree as forked: caught (exit 83)
#   2  canary, no read again after a reused page: caught (wrong reads)
#   3  the reader commits a write: refused (exit 68), the store unchanged
# The owner reopens the store and checks every slot after each mode.
# Usage: sh tests/store/eng_reader.sh [N [ROUNDS]]   (defaults 100000 30)
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
N=${1:-100000}
ROUNDS=${2:-30}
T=${TMPDIR:-/tmp}/tl-store-eng-reader.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
BASE="src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/mpt_mem.tl $S/state_root.tl $S/lines.tl $S/kv_rng.tl"
"$TLC" build0 $BASE $S/filedisk.tl $S/kv.tl $S/trie_db.tl $S/eng.tl $S/eng_layers.tl $S/eng_file.tl src-tl/tests/eng_reader.tl -o "$T/eng_reader" >/dev/null || { echo "store eng_reader build FAILED"; exit 1; }
fail=0
for m in 0 1 2 3; do
  rm -f "$T/s.db"
  out=$("$T/eng_reader" "$T/s.db" "$N" "$ROUNDS" "$m" 2>&1 | tail -1)
  case "$out" in
    *" ok=1") echo "store eng_reader ok   $out" ;;
    *) echo "store eng_reader FAIL $out"; fail=1 ;;
  esac
done
exit $fail

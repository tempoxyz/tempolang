#!/bin/sh
# state_destroy / state_exists / state_has_storage semantics of the node
# state (node/state_store.tl over node/witness.tl, and node/state_vec.tl):
# builds src-tl/drivers/node_state_destroy.tl both ways and runs it.
# usage: tests/node/state/run.sh <tlc>   (from the repository root)
# Env: CRYPTO_DIR (keccak256), STORE_DIR (tl-store: rlp/mpt/state_root.tl
# for the independent expected root; default src-tl/store).
set -eu
TLC=$1
S=src-tl
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
T=${STORE_DIR:-$S/store}
# keccak256 comes with $CRYPTO (main moved store/keccak.tl into crypto/).
REF="$T/mpt.tl $T/state_root.tl"
if [ -f "$T/keccak.tl" ]; then REF="$T/keccak.tl $REF"; fi
HEAD="$S/rt.tl $S/node/hex.tl $S/rlp.tl $S/node/rlp.tl"
bad=0
for mode in witness vec; do
  if [ $mode = vec ]; then
    ST="$S/node/state_vec.tl"; echo "const SD_VEC = 1;" > "$OUT/mode.tl"
  else
    ST="$S/node/state_store.tl"; echo "const SD_VEC = 0;" > "$OUT/mode.tl"
  fi
  "$TLC" build0 $HEAD $CRYPTO $REF $S/node/iface.tl $S/node/witness.tl $ST "$OUT/mode.tl" $S/drivers/node_state_destroy.tl -o "$OUT/sd_$mode" > /dev/null
  "$OUT/sd_$mode" < /dev/null || { echo "$mode exited $?"; bad=1; }
done
exit $bad

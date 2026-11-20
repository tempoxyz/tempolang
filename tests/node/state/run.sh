#!/bin/sh
# state_destroy / state_exists / state_has_storage semantics of the node
# state (node/state_store.tl over node/witness.tl, and node/state_vec.tl):
# builds src-tl/drivers/node_state_destroy.tl both ways and runs it; then
# src-tl/drivers/node_state_cc.tl both ways: TIP-1108 config commitments in
# account leaves (roots against alloy-trie's, malformed and pre-T14
# extensions rejected). Then src-tl/drivers/node_state_slots.tl in witness
# mode: a block over 131,072 prestate slots must read, write and revert them
# within a timeout (ss_find's index; a scan of every slot takes about a minute).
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
HEAD="$S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl"
# state_store.tl and state_vec.tl type nonces with exec/abi.tl's unit.
printf 'unit Nonce;\n' > "$OUT/units.tl"
bad=0
for mode in witness vec; do
  if [ $mode = vec ]; then
    ST="$S/node/state_vec.tl"; printf 'const SD_VEC = 1;\nconst CC_VEC = 1;\n' > "$OUT/mode.tl"
  else
    ST="$S/node/state_store.tl"; printf 'const SD_VEC = 0;\nconst CC_VEC = 0;\n' > "$OUT/mode.tl"
  fi
  "$TLC" build0 $HEAD $CRYPTO $REF "$OUT/units.tl" $S/node/iface.tl $S/node/witness.tl $ST $S/node/state_api.tl "$OUT/mode.tl" $S/drivers/node_state_destroy.tl -o "$OUT/sd_$mode" > /dev/null
  "$OUT/sd_$mode" < /dev/null || { echo "$mode exited $?"; bad=1; }
  "$TLC" build0 $HEAD $CRYPTO $REF "$OUT/units.tl" $S/node/iface.tl $S/node/witness.tl $ST $S/node/state_api.tl "$OUT/mode.tl" $S/drivers/node_state_cc.tl -o "$OUT/cc_$mode" > /dev/null
  "$OUT/cc_$mode" < /dev/null || { echo "cc $mode exited $?"; bad=1; }
done
"$TLC" build0 $HEAD $CRYPTO $REF "$OUT/units.tl" $S/node/iface.tl $S/node/witness.tl $S/node/state_store.tl $S/node/state_api.tl $S/drivers/node_state_slots.tl -o "$OUT/slots" > /dev/null
timeout 20 "$OUT/slots" < /dev/null || { echo "slots exited $? (124: over the 20 s timeout)"; bad=1; }
exit $bad

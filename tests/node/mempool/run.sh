#!/bin/sh
# The validator mempool's hash tables (drivers/node_mempool.tl over
# node/mempool.tl): live lookups and the included set against a scan of the
# ring through a full ring, drops, duplicates, the included ring's
# eviction, mp_unseen and expiry. No input, no network.
# usage: tests/node/mempool/run.sh <tlc>   (from the repository root)
# Exits 1 on any failure.
set -eu
TLC=$1
S=src-tl
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
CODEC="$S/rlp.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
"$TLC" build0 $S/rt.tl $S/node/hex.tl $CRYPTO $CODEC $S/node/mempool.tl $S/drivers/node_mempool.tl -o "$OUT/mp" > /dev/null
"$OUT/mp" > "$OUT/o" || { cat "$OUT/o"; echo "mempool: FAIL"; exit 1; }
cat "$OUT/o"
# found: live after the re-adds, which evict the oldest live entries while
# the ring's positions (holes included) are full
grep -q '^mempool adds=36384 full=3616 found=25486 dropped=10922 dup=21846 readded=10922 included=65536 forgotten=1000 seen=1 expired=16229 live=0 checks=218304 mismatches=0$' "$OUT/o" || { echo "mempool: FAIL"; exit 1; }
echo "mempool: ok"

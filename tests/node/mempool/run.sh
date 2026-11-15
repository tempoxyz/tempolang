#!/bin/sh
# The validator mempool's hash tables (drivers/node_mempool.tl over
# node/mempool.tl): live lookups and the included set against a scan of the
# ring through a full ring, drops, duplicates, the included ring's
# eviction, mp_unseen and expiry, and a full ring of young entries
# refusing a newcomer; TL_TRACE's admitted lines. No input, no network.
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
# the counts depend on the ring's size (MP_N); the driver checks each of
# them against the ring and exits 1 on any disagreement, so the line only
# has to be complete and agree with the scans
grep -q '^mempool adds=[0-9]* full=3616 found=[0-9]* .* live=0 .*checks=[0-9]* mismatches=0$' "$OUT/o" || { echo "mempool: FAIL"; exit 1; }
# TL_TRACE's admitted lines: as many as the driver sampled, none while off
t=$(sed -n 's/^mempool traced=//p' "$OUT/o")
[ "${t:-0}" -gt 0 ] && [ "$(grep -c '^TA [0-9a-f]\{16\} [0-9]*$' "$OUT/o")" = "$t" ] || { echo "mempool: trace FAIL"; exit 1; }
echo "mempool: ok"

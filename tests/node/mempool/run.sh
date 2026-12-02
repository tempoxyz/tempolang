#!/bin/sh
# The validator mempool's hash tables (drivers/node_mempool.tl over
# node/mempool.tl): live lookups and the included set against a scan of the
# ring through a full ring, drops, duplicates, the included ring's
# eviction, mp_unseen and expiry, and a full ring of young entries
# refusing a newcomer; expiring transactions leaving at their valid_before
# (the RPC hold's waiting count with them); TL_TRACE's admitted lines; a
# full index table halting with 97. No input, no network.
# usage: tests/node/mempool/run.sh <tlc>   (from the repository root)
# Exits 1 on any failure.
set -eu
TLC=$1
S=src-tl
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
"$TLC" build0 $S/rt.tl $S/lib/os.tl $S/sys.tl $S/node/hex.tl $CRYPTO $CODEC $S/node/mempool.tl $S/node/vr_hold.tl $S/drivers/node_mempool.tl -o "$OUT/mp" > /dev/null
"$OUT/mp" > "$OUT/o" || { cat "$OUT/o"; echo "mempool: FAIL"; exit 1; }
cat "$OUT/o"
# the counts depend on the ring's size (MP_N); the driver checks each of
# them against the ring and exits 1 on any disagreement, so the line only
# has to be complete and agree with the scans
grep -q '^mempool adds=[0-9]* full=3616 found=[0-9]* .* live=0 .*checks=[0-9]* mismatches=0$' "$OUT/o" || { echo "mempool: FAIL"; exit 1; }
# TL_TRACE's admitted lines: as many as the driver sampled, none while off
t=$(sed -n 's/^mempool traced=//p' "$OUT/o")
[ "${t:-0}" -gt 0 ] && [ "$(grep -c '^TA [0-9a-f]\{16\} [0-9]*$' "$OUT/o")" = "$t" ] || { echo "mempool: trace FAIL"; exit 1; }
# holes behind a young live entry: the newcomer is admitted by moving it to
# the tail (node/mempool.tl mp_compact); canary: TL_MP_COMPACT=0 refuses it
grep -q '^mempool compact accepted=1 moved=1 live=2$' "$OUT/o" || { echo "mempool: compaction FAIL"; exit 1; }
st=0; TL_MP_COMPACT=0 "$OUT/mp" > "$OUT/c0" || st=$?
if [ "$st" = 1 ] && grep -q '^mempool compact accepted=0 ' "$OUT/c0"; then echo "mempool: compaction canary (TL_MP_COMPACT=0 refuses): caught"; else echo "mempool: compaction canary exit $st: FAIL"; exit 1; fi
# expiring transactions (0x76) leave at their valid_before with no feed open
# (node/mempool.tl mp_vb_expire), and the RPC hold's waiting count drops
grep -q '^mempool valid_before left=3 waiting_before=8 waiting_after=5 live=2$' "$OUT/o" || { echo "mempool: valid_before FAIL"; exit 1; }
# the TTL with no feed open (an RPC-fed validator): entries past MP_TTL_MS leave
grep -q '^mempool ttl left=2 live=0$' "$OUT/o" || { echo "mempool: ttl without a feed FAIL ($(grep '^mempool ttl' "$OUT/o"))"; exit 1; }
# the ring's occupancy hold (on by default, node/mempool.tl MP_OCC_LIM):
# a feed of 100,000 lines stops at 98,304 live entries with the rest left in
# the feed, and 1000 entries leaving let exactly 1000 more in; TL_MP_OCC_LIM
# sets another limit (65,536 here); canary: TL_MP_OCC_HOLD=0 adds every line
# (100,000 live, 99,000 after the drop)
awk 'BEGIN { for (i = 0; i < 100000; i++) { s = "T "; for (k = 0; k < 25; k++) s = s sprintf("%08x", i * 25 + k); print s } }' > "$OUT/feed"
"$OUT/mp" occ "$OUT/feed" > "$OUT/occ" || { cat "$OUT/occ"; echo "mempool: occupancy hold exit: FAIL"; exit 1; }
grep -q '^mempool occ live=98304 stops=[1-9][0-9]* added=1000 live=98304$' "$OUT/occ" || { cat "$OUT/occ"; echo "mempool: occupancy hold FAIL"; exit 1; }
TL_MP_OCC_LIM=65536 "$OUT/mp" occ "$OUT/feed" > "$OUT/occl" || { cat "$OUT/occl"; echo "mempool: occupancy hold limit exit: FAIL"; exit 1; }
grep -q '^mempool occ live=65536 stops=[1-9][0-9]* added=1000 live=65536$' "$OUT/occl" || { cat "$OUT/occl"; echo "mempool: occupancy hold limit FAIL"; exit 1; }
TL_MP_OCC_HOLD=0 "$OUT/mp" occ "$OUT/feed" > "$OUT/occ0" || { cat "$OUT/occ0"; echo "mempool: occupancy hold off exit: FAIL"; exit 1; }
if grep -q '^mempool occ live=100000 stops=0 added=0 live=99000$' "$OUT/occ0"; then echo "mempool: occupancy hold canary (TL_MP_OCC_HOLD=0: every line added): caught"; else cat "$OUT/occ0"; echo "mempool: occupancy hold canary FAIL"; exit 1; fi
cat "$OUT/occ"
# a full mp_ix (put) and a full mp_incx (lookup) halt with 97
for m in ix inc; do
    st=0; "$OUT/mp" $m > "$OUT/f" || st=$?
    [ "$st" = 97 ] || { cat "$OUT/f"; echo "mempool: full $m exit $st, want 97: FAIL"; exit 1; }
done
echo "mempool: ok"

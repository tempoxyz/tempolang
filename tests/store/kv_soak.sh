#!/bin/sh
# Sharded crash-consistency soak of src-tl/store/kv.tl: splits SEEDS seeds
# (default 100000) into SHARDS shards (default the number of CPUs) that run
# tests/store/kv_dst.sh in parallel with seed offsets FIRST = 1 + i * per,
# and sums crashes, survived and violations per pass. Canaries run in
# shard 0 only, over CANARY_SEEDS seeds (default 200; they only need to be
# caught). Environment as for
# kv_dst.sh (TLC, KV, MIX, ROT, MIS, GAP, KV_DST_GAPS, KV_DST_CORRUPT);
# LOGDIR keeps each shard's log (default $TMPDIR/kv_soak.<pid>, removed
# when everything passed).
# Usage: tests/store/kv_soak.sh [seeds [ops [shards]]]
# Prints one "kv_soak pass=.." line per pass, the canaries, then
# "kv_soak seeds=.. shards=.. crashes=.. survived=.. violations=.." over the
# gating passes, and exits non-zero when any shard failed.
set -eu
cd "$(dirname "$0")/../.."
SEEDS=${1:-100000}
OPS=${2:-2000}
SHARDS=${3:-$(nproc 2>/dev/null || echo 4)}
TLC=${TLC:-target/release/tlc}
export TLC
LOGDIR=${LOGDIR:-${TMPDIR:-/tmp}/kv_soak.$$}
mkdir -p "$LOGDIR"
per=$(( (SEEDS + SHARDS - 1) / SHARDS ))
pids=
i=0
while [ $i -lt "$SHARDS" ]; do
    first=$((1 + i * per))
    n=$per
    [ $((first + n - 1)) -gt "$SEEDS" ] && n=$((SEEDS - first + 1))
    [ "$n" -le 0 ] && break
    (
        if [ $i = 0 ]; then
            JOBS=1 FIRST=$first CSEEDS=${CANARY_SEEDS:-200} sh tests/store/kv_dst.sh "$n" "$OPS"
        else
            JOBS=1 FIRST=$first CANARIES=none sh tests/store/kv_dst.sh "$n" "$OPS"
        fi
        echo "shard_rc=$?"
    ) > "$LOGDIR/shard.$i" 2>&1 &
    pids="$pids $!"
    i=$((i + 1))
done
wait $pids || true
fail=0
for f in "$LOGDIR"/shard.*; do
    grep -q '^shard_rc=0$' "$f" || { echo "FAIL $(basename "$f"): $(grep -E '^(FAIL|kv_dst .*crashed|shard_rc)' "$f" | tr '\n' ' ')"; fail=1; }
done
cat "$LOGDIR"/shard.* | awk -v seeds="$SEEDS" -v shards="$i" '
    $1 == "kv_dst" && $2 ~ /^pass=/ {
        p = substr($2, 6); if (!(p in seen)) { seen[p] = 1; order[n++] = p }
        for (k = 3; k <= NF; k++) { split($k, a, "="); if (a[1] != "seeds" && a[1] != "ops" && a[1] != "gapmask") sum[p, a[1]] += a[2]; if (!((p, a[1]) in has)) { has[p, a[1]] = 1; keys[p] = keys[p] " " a[1] } }
    }
    $1 == "WARN" { warn[substr($3, 1, length($3) - 1)] = 1 }
    $1 == "canary" || ($1 == "FAIL" && $2 == "canary") { print }
    $1 == "fault" { if (!($2 in cw)) forder[fn++] = $2; split($3, a, "="); split($4, b, "="); cw[$2] += a[2]; ev[$2] += b[2] }
    END {
        for (q = 0; q < n; q++) {
            p = order[q]; line = "kv_soak pass=" p
            m = split(keys[p], ks, " ")
            for (k = 1; k <= m; k++) if (ks[k] != "seeds" && ks[k] != "ops" && ks[k] != "gapmask") line = line " " ks[k] "=" sum[p, ks[k]]
            print line (p in warn ? " (warn)" : "")
            if (!(p in warn)) { tc += sum[p, "crashes"]; ts += sum[p, "survived"]; tv += sum[p, "violations"] }
        }
        for (q = 0; q < fn; q++) printf "fault %-13s crashes=%-8d events=%d\n", forder[q], cw[forder[q]], ev[forder[q]]
        printf "kv_soak seeds=%d shards=%d crashes=%d survived=%d violations=%d\n", seeds, shards, tc, ts, tv
    }'
if [ $fail = 0 ]; then
    rm -rf "$LOGDIR"
    echo "kv_soak ok"
else
    echo "kv_soak logs in $LOGDIR"
fi
exit $fail

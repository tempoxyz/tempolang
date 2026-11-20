#!/bin/sh
# Regression check for kv.tl's victim search (kv_evict): a bulk load whose
# commits each dirty far more nodes than a small pool holds, so nearly every
# eviction must spill a dirty node first. kv_bench prints evictions and
# evict_steps (slots the CLOCK hand looked at); the steps per eviction must
# stay below MAX whatever the pool size. Before the bounded search an
# eviction could sweep the pool three times (these loads measured 127 steps
# per eviction at pool 64 and 4,577 at pool 4,096) and a 1 GiB eng.tl import
# spent ~99% of its time there; after it, 22 and 10. Also checks kv_verify and sampled gets (kv_bench's own exit).
# Usage: sh tests/store/kv_evict.sh   (KV_EVICT="keys batch pool ..." runs
#   those loads instead of the defaults, three numbers per load: e.g.
#   KV_EVICT="2000000 20000 256" with KV_EVICT_DISK=1024; MAX overrides 64)
set -eu
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
T=${TMPDIR:-/tmp}/kv_evict.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
MAX=${MAX:-64}
DISK=${KV_EVICT_DISK:-400}
"$TLC" build0 src-tl/rt.tl src-tl/store/kv_rng.tl src-tl/store/simdisk.tl \
    src-tl/store/kv.tl src-tl/store/drivers/kv_bench.tl -o "$T/kv_bench" >/dev/null ||
    { echo "store kv_evict: build FAILED"; exit 1; }
fail=0
# shellcheck disable=SC2086
set -- ${KV_EVICT:-300000 20000 64 300000 20000 4096}
while [ $# -ge 3 ]; do
    k=$1; b=$2; p=$3; shift 3
    s=$(date +%s%N)
    res=$("$T/kv_bench" "$k" "$b" 32 0 "$DISK" 64 "$p") || { echo "store kv_evict keys=$k batch=$b pool=$p: kv_bench FAILED: $res"; fail=1; continue; }
    ms=$(( ($(date +%s%N) - s) / 1000000 ))
    get() { printf '%s\n' "$res" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
    ev=$(get evictions); st=$(get evict_steps); sp=$(get spills); cpu=$(get load_cpu_ms)
    per=$(( st / (ev + 1) ))
    line="keys=$k batch=$b pool=$p evictions=$ev spills=$sp evict_steps=$st steps_per_eviction=$per load_cpu_ms=$cpu wall_ms=$ms"
    if [ "$ev" -gt 0 ] && [ "$per" -le "$MAX" ]; then
        echo "store kv_evict: ok $line"
    else
        echo "store kv_evict: FAIL $line (want evictions > 0, steps_per_eviction <= $MAX)"
        fail=1
    fi
done
exit $fail

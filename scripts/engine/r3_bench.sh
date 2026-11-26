#!/bin/sh
# The r3 root engine (src-tl/store/r3.tl, docs/engine/r3.md) under the
# scoreboard's write pattern (store/drivers/r3_bench.tl): expiring-nonce
# inserts, ring updates and deletes plus token balance writes per tx, into
# tries shaped like a bloated state (virtual token tries of BLOAT leaves each).
# Results count only from the bench box (m4-metal-large, EPYC 9254), N >= 3.
#
#   sh scripts/engine/r3_bench.sh [N]       N runs of each config (default 3)
#
# Env: R (workers, default 8), TXS (per block, 40000), BLOCKS (10), RING
# (3000000), WINDOW (1000000), BLOATS ("0 41000000 420000000": none, the
# 10 GiB and the 100 GiB shapes, per token), HOLDERS (2000), FLUSH (writes
# per worker between hash-ahead passes, 8192), PACE (block ms the producer
# spreads each block's writes over, 400; 0: as fast as it can), AHK
# (hash-ahead depth cutoff, the engine's default), CPUS (taskset list).
# Prints each run's summary line, then per config the median and spread.
set -u
cd "$(dirname "$0")/../.."
N=${1:-3}
T=${TMPDIR:-/tmp}/r3bench.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
sh scripts/build0.sh -o "$T/r3b" src-tl/rt.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/jit_map.tl src-tl/crypto/x86_jit.tl src-tl/crypto/keccak_jit.tl src-tl/rlp.tl $S/mpt.tl $S/pages.tl $S/r3_sys.tl $S/r3.tl $S/drivers/r3_bench.tl || { echo "r3_bench build FAILED"; exit 1; }
pin=
[ -n "${CPUS:-}" ] && pin="taskset -c $CPUS"
echo "r3_bench head=$(git rev-parse --short HEAD) host=$(hostname) cpu=\"$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | sed 's/^ //')\" cores=$(nproc)"
for bloat in ${BLOATS:-0 41000000 420000000}; do
    i=1
    : > "$T/runs"
    while [ $i -le "$N" ]; do
        out=$($pin "$T/r3b" ${R:-8} ${TXS:-40000} ${BLOCKS:-10} ${RING:-3000000} ${WINDOW:-1000000} $bloat ${HOLDERS:-2000} ${FLUSH:-8192} $i 0 ${PACE:-400} ${AHK:-4} | tail -1)
        echo "$out"
        echo "$out" >> "$T/runs"
        i=$((i + 1))
    done
    awk -v bloat=$bloat '
      { for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] } r[NR] = v["root_ms_med"]; c[NR] = v["cpu_us_tx"]; h[NR] = v["hashes_tx"] }
      function med(a, n,   i, j, t, b) { for (i = 1; i <= n; i++) b[i] = a[i]; for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (b[j] + 0 < b[i] + 0) { t = b[i]; b[i] = b[j]; b[j] = t } return b[int((n + 1) / 2)] " (" b[1] "-" b[n] ")" }
      END { print "r3_bench summary bloat=" bloat " N=" NR " root_ms_med=" med(r, NR) " cpu_us_tx=" med(c, NR) " hashes_tx=" med(h, NR) }' "$T/runs"
done

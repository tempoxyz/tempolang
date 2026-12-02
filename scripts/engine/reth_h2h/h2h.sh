#!/bin/sh
# Head-to-head: r3 (store/r3.tl, scripts/engine/r3_bench.sh's workload) against reth's
# sparse-trie state root task (reth's DefaultStateRootStrategy: ArenaParallelSparseTrie, its proof
# workers over MDBX, the trie kept across blocks) on the same writes, box and cores.
# docs/engine/reth_h2h.md has the method and the results.
#
#   sh scripts/engine/reth_h2h/h2h.sh [N]          N interleaved rounds (default 3)
#
# Env: RETH_BIN (the sr-h2h binary, built by build.sh), DB (directory for reth's MDBX datadirs,
# one per shape, made once by "sr-h2h gen"), CPUS (taskset list for both, default 0-15),
# R (r3 workers, 8), TXS (40000), BLOCKS (10), RBLOCKS (reth's measured blocks, 10), WARM (reth's
# unmeasured blocks before them, 5), BLOATS ("0 41000000"), PACE (400), CHUNK (transactions per
# reth update message, 1), FLUSH (16384), AHK (4), RING (3000000), WINDOW (1000000), HOLDERS (2000).
set -u
cd "$(dirname "$0")/../../.."
N=${1:-3}
: "${RETH_BIN:?set RETH_BIN to the sr-h2h binary}"
DB=${DB:-/data/h2h}
CPUS=${CPUS:-0-15}
T=${TMPDIR:-/tmp}/h2h.$$
mkdir -p "$T" "$DB"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
sh scripts/build0.sh -o "$T/r3b" src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/jit_map.tl src-tl/crypto/x86_jit.tl src-tl/crypto/keccak_jit.tl src-tl/rlp.tl $S/mpt.tl $S/pages.tl $S/r3_sys.tl $S/r3.tl $S/r3x_none.tl $S/drivers/r3_bench.tl src-tl/x86dec.tl src-tl/crypto/jit_bound.tl || { echo "r3_bench build FAILED"; exit 1; }
RING=${RING:-3000000} WINDOW=${WINDOW:-1000000} HOLDERS=${HOLDERS:-2000}
echo "h2h head=$(git rev-parse --short HEAD 2>/dev/null) cpu=\"$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | sed 's/^ //')\" cpus=$CPUS governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null) thp=$(sed 's/.*\[\(.*\)\].*/\1/' /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null)"
for b in ${BLOATS:-0 41000000}; do
    [ -f "$DB/$b/h2h.root" ] || "$RETH_BIN" gen "$DB/$b" "$b" "$RING" "$WINDOW" "$HOLDERS" 1 | tail -1
done
r3() { taskset -c "$CPUS" "$T/r3b" ${R:-8} ${TXS:-40000} ${BLOCKS:-10} "$RING" "$WINDOW" "$1" "$HOLDERS" ${FLUSH:-16384} 1 0 ${PACE:-400} ${AHK:-4} 0 | tail -1; }
rh() { taskset -c "$CPUS" "$RETH_BIN" run "$DB/$1" ${TXS:-40000} ${RBLOCKS:-10} ${WARM:-5} ${PACE:-400} ${CHUNK:-1} "$RING" "$WINDOW" "$HOLDERS" 1 2>"$T/reth.err.$1" | tail -1; }
set -- ${BLOATS:-0 41000000}
r3 "$1" > /dev/null; rh "$1" > /dev/null
i=1
while [ "$i" -le "$N" ]; do
    for b in ${BLOATS:-0 41000000}; do
        for e in r3 rh; do
            out=$($e "$b")
            echo "round=$i engine=$e bloat=$b $out"
            echo "$out" >> "$T/runs.$e.$b"
        done
    done
    i=$((i + 1))
done
for b in ${BLOATS:-0 41000000}; do
    for e in r3 rh; do
        awk -v b=$b -v e=$e '
          { for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] } r[NR] = v["root_ms_med"]; c[NR] = v["cpu_us_tx"]; h[NR] = v["hashes_tx"] }
          function med(a, n,   i, j, t, x) { for (i = 1; i <= n; i++) x[i] = a[i]; for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (x[j] + 0 < x[i] + 0) { t = x[i]; x[i] = x[j]; x[j] = t } return x[int((n + 1) / 2)] " (" x[1] "-" x[n] ")" }
          END { print "h2h summary engine=" e " bloat=" b " N=" NR " root_ms_med=" med(r, NR) " cpu_us_tx=" med(c, NR) " hashes_tx=" med(h, NR) }' "$T/runs.$e.$b"
    done
done

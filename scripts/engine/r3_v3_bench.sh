#!/bin/sh
# r3 over disk3's provider (store/v3_r3p.tl over a datadir v2) instead of
# r3_bench's virtual bloat: r3_bench's workload on the keys and values reth's
# database holds in the head-to-head (docs/engine/reth_h2h.md, sr-h2h gen),
# driven by store/drivers/r3_v3_bench.tl.
#
#   sh scripts/engine/r3_v3_bench.sh [N]       N rounds (default 3)
#
# Builds, once per shape, a datadir v2 at $DATA/b$BLOAT.v2 holding r3_bench's
# state after its fill with BLOAT real leaves per token trie and BLOAT / 4
# real accounts (r3_v3_bench b: staged in key-ordered batches through
# v2_commit, every trie at the bucket depth an import gives it), and checks
# its root against sr-h2h gen's root8 for the same shape (GEN_ROOT8_$BLOAT;
# built in: 100000 8689540064150000005, 41000000 10934072819223944619,
# 420000000 3843668720195318011). Then per round, interleaved,
# one run per shape and TAILS config (after one discarded warm-up run): R
# forked r3 workers over the datadir (nothing written to it, as reth's
# database stays at its fill), WARM unmeasured blocks then BLOCKS measured,
# as sr-h2h run counts them, so the last root8 equals sr-h2h run's for the
# same WARM + BLOCKS (no bloat: 7655881902176194142, 10 GiB:
# 10425107832240469736 after 5 + 140; checked when RUN_ROOT8_$BLOAT is set,
# built in for those two at the defaults). Prints each run's summary line,
# then per config the median and range of close-to-root, worker CPU and
# hashes.
# Env: DATA (default $TMPDIR/r3v3), BLOATS ("0 41000000"; 420000000 is the
# 100 GiB shape), R (8), TXS (40000), BLOCKS (140), WARM (5), RING (3000000),
# WINDOW (1000000), HOLDERS (2000), FLUSH (16384), PACE (400), AHK (4),
# TL_D3_R3_PROV (the provider's v3p_pmode, as the node reads it; default 3),
# TAILS (r3_bench.sh's: "0" off, T or T,H), BUCKET (v2's leaves per bucket at
# build, 0: v2's default 512), CHECK (1: every root also against
# v2_root_pending, slow), WARMUP (ms the run waits for the nonce trie's
# warm-up after the start, as disk3's TL_D3_R3_WARM; 30000), CPUS (taskset
# list).
# Disk: about 45 bytes a leaf (8.1 GB at 41M, about 83 GB at 420M). Build
# time: 52 min at 41M on the 4-vCPU Hand under load (gen 35 min, mostly
# staging through v2's write path, commits 17 min; est. 15-20 min on the bench
# box), and at 420M about 10x the writes and commits (est. 2.5-3 h on the box;
# sr-h2h gen takes 32 min there). Results count only from the bench box,
# N >= 3; Hand numbers are ratios.
set -u
cd "$(dirname "$0")/../.."
N=${1:-3}
T=${TMPDIR:-/tmp}/r3v3.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
DATA=${DATA:-${TMPDIR:-/tmp}/r3v3}
mkdir -p "$DATA"
TLC=${TLC:-tests/store/tlc}
S=src-tl/store
L="src-tl/rt.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/jit_map.tl src-tl/crypto/x86_jit.tl src-tl/crypto/keccak_jit.tl src-tl/x86dec.tl src-tl/crypto/jit_bound.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/v2_nrun.tl"
# shellcheck disable=SC2086
"$TLC" build0 $L $S/v2_file.tl $S/v2_wal_file.tl $S/uring.tl $S/v2_file_batch.tl src-tl/xe/xe_sys.tl $S/r3_sys.tl $S/r3.tl $S/r3x_none.tl $S/v3_r3p.tl $S/drivers/r3_v3_bench.tl -o "$T/v3b" > /dev/null || { echo "r3_v3_bench build FAILED"; exit 1; }
RING=${RING:-3000000} WINDOW=${WINDOW:-1000000} HOLDERS=${HOLDERS:-2000}
PROV=${TL_D3_R3_PROV:-3}
pin=
[ -n "${CPUS:-}" ] && pin="taskset -c $CPUS"
echo "r3_v3_bench head=$(git rev-parse --short HEAD 2>/dev/null) cpu=\"$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | sed 's/^ //')\" cores=$(nproc) governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null) prov=$PROV"
for b in ${BLOATS:-0 41000000}; do
    if [ ! -f "$DATA/b$b.v2.ok" ]; then
        rm -f "$DATA/b$b.v2"*
        out=$("$T/v3b" b "$DATA/b$b.v2" "$b" "$RING" "$WINDOW" "$HOLDERS" 1 ${BUCKET:-0} | tail -1)
        echo "$out"
        case "$out" in *" fail=0 "*) ;; *) echo "r3_v3_bench gen bloat=$b FAILED"; exit 1 ;; esac
        case $b in 100000) d=8689540064150000005 ;; 41000000) d=10934072819223944619 ;; 420000000) d=3843668720195318011 ;; *) d= ;; esac
        want=$(eval echo "\${GEN_ROOT8_$b:-$d}")
        if [ -n "$want" ]; then
            case "$out" in *" root8=$want"*) ;; *) echo "r3_v3_bench gen bloat=$b root8 differs from GEN_ROOT8_$b=$want"; exit 1 ;; esac
        fi
        echo "$out" > "$DATA/b$b.v2.ok"
    fi
done
run() { # run BLOAT TAILSPEC
    tl=$(echo "$2,0" | cut -d, -f1-2 | tr ',' ' ')
    # shellcheck disable=SC2086
    $pin "$T/v3b" r "$DATA/b$1.v2" ${R:-8} ${TXS:-40000} ${BLOCKS:-140} ${WARM:-5} "$RING" "$WINDOW" "$HOLDERS" ${FLUSH:-16384} 1 ${PACE:-400} ${AHK:-4} "$PROV" ${CHECK:-0} $tl ${WARMUP:-30000} | tail -1
}
set -- ${BLOATS:-0 41000000}
run "$1" 0 > /dev/null
i=1
while [ "$i" -le "$N" ]; do
    for b in ${BLOATS:-0 41000000}; do
        for tl in ${TAILS:-0}; do
            out=$(run "$b" "$tl")
            echo "round=$i bloat=$b tails=$tl $out"
            d=
            if [ "${TXS:-40000}" = 40000 ] && [ "${BLOCKS:-140}" = 140 ] && [ "${WARM:-5}" = 5 ]; then
                case $b in 0) d=7655881902176194142 ;; 41000000) d=10425107832240469736 ;; esac
            fi
            want=$(eval echo "\${RUN_ROOT8_$b:-$d}")
            if [ -n "$want" ]; then
                case "$out" in *" root8=$want"*) ;; *) echo "r3_v3_bench run bloat=$b root8 differs from reth's $want"; exit 1 ;; esac
            fi
            echo "$out" >> "$T/runs.$b.$tl"
        done
    done
    i=$((i + 1))
done
for b in ${BLOATS:-0 41000000}; do
    for tl in ${TAILS:-0}; do
        awk -v bloat="$b" -v tl="$tl" -v prov="$PROV" '
          { for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] } r[NR] = v["root_ms_med"]; p[NR] = v["p90"]; x[NR] = v["max"]; c[NR] = v["cpu_us_tx"]; h[NR] = v["hashes_tx"]; rt[NR] = v["root8"] }
          function med(a, n,   i, j, t, y) { for (i = 1; i <= n; i++) y[i] = a[i]; for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (y[j] + 0 < y[i] + 0) { t = y[i]; y[i] = y[j]; y[j] = t } return y[int((n + 1) / 2)] " (" y[1] "-" y[n] ")" }
          END { print "r3_v3_bench summary bloat=" bloat " prov=" prov " tails=" tl " N=" NR " root_ms_med=" med(r, NR) " p90=" med(p, NR) " max=" med(x, NR) " cpu_us_tx=" med(c, NR) " hashes_tx=" med(h, NR) " root8=" rt[NR] }' "$T/runs.$b.$tl"
    done
done

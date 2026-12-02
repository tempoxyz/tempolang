#!/bin/sh
# The r3 root engine (src-tl/store/r3.tl, docs/engine/r3.md) under the
# scoreboard's write pattern (store/drivers/r3_bench.tl): expiring-nonce
# inserts, ring updates and deletes plus token balance writes per tx, into
# tries shaped like a bloated state (virtual token tries of BLOAT leaves each).
# Results count only from the bench box (m4-metal-large, EPYC 9254), N >= 3.
#
#   sh scripts/engine/r3_bench.sh [N]       N rounds (default 3)
#
# Configs run interleaved, one of each per round (after one discarded
# warm-up run), so drift over a session lands on every config alike. Every
# run uses the same seed (SEEDS=rot: round i uses seed i, which changes the
# workload's keys too).
# Env: R (workers, default 8), TXS (per block, 40000), BLOCKS (10), RING
# (3000000), WINDOW (1000000), BLOATS ("0 41000000 420000000": none, the
# 10 GiB and the 100 GiB shapes, per token), NOHOTS ("0": hot-leaf deferral
# on; "0 1" compares), HOLDERS (2000), FLUSH (writes per worker between
# hash-ahead passes, 16384), PACE (block ms the producer spreads each block's
# writes over, 400; 0: as fast as it can), AHK (hash-ahead depth cutoff, 4),
# CPUS (taskset list), ADVS (skewed-key configs, each ADV,ADVP,ADVK,ADVW,ADVD,ADVO as
# r3_bench.tl's arguments 15..20, default "0": none; e.g. "0 100,1,20000,2,0,1": a
# block of transfers between holders whose balance slots hash under one nibble of
# token 0's trie),
# SPLITS (regions, r3_bench.tl argument 21: "0" default; "0 1" compares the
# fixed partition with load-based regions; the summary adds the busiest
# worker's CPU and the skew),
# TAILS (the late passes, r3_bench.tl arguments 23 and 24, store/r3.tl
# r3_config_tail: each config T or T,H: T > 1 one hash-ahead pass T records
# before a block's predicted end, T 1 the adaptive ones (timed so each ends
# before the close), H 1 hashing the hot leaves in them too; "0" default,
# off; "0 1 1024" compares; the summary adds close_h, the hashes in a
# worker's close per block, and ctl_us, the close's timeline per run:
# store/drivers/r3_bench.tl's t0/t1/t2/t3/t4/m0/m1/bl, us a block).
# An ADVS spec shorter than its six fields takes r3_bench.tl's defaults for
# the rest (1, 10000, 3, 0, 0), so SPLIT, SPMIN and the TAILS fields land at
# their own positions (arguments 21..24).
# Prints each run's summary line, then per config the median and range.
# Set the cpufreq governor to performance first (the header prints it):
# under schedutil a paced run's idle gaps let the clock drop, and the same
# config differed by up to 30% between runs on the bench box (2026-11-26).
set -u
cd "$(dirname "$0")/../.."
N=${1:-3}
T=${TMPDIR:-/tmp}/r3bench.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
sh scripts/build0.sh -o "$T/r3b" src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/jit_map.tl src-tl/crypto/x86_jit.tl src-tl/crypto/keccak_jit.tl src-tl/rlp.tl $S/mpt.tl $S/pages.tl src-tl/xe/xe_sys.tl $S/r3_sys.tl $S/r3.tl $S/r3x_none.tl $S/drivers/r3_bench.tl src-tl/x86dec.tl src-tl/crypto/jit_bound.tl || { echo "r3_bench build FAILED"; exit 1; }
pin=
[ -n "${CPUS:-}" ] && pin="taskset -c $CPUS"
head=$(git rev-parse --short HEAD 2>/dev/null || cat .r3_head 2>/dev/null || echo unknown)
echo "r3_bench head=$head host=$(hostname) cpu=\"$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | sed 's/^ //')\" cores=$(nproc) thp=$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null | sed 's/.*\[\(.*\)\].*/\1/') governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)"
run() { # run BLOAT NOHOT SEED [ADVSPEC [SPLIT [TAILSPEC]]]
    $pin "$T/r3b" ${R:-8} ${TXS:-40000} ${BLOCKS:-10} ${RING:-3000000} ${WINDOW:-1000000} $1 ${HOLDERS:-2000} ${FLUSH:-16384} $3 0 ${PACE:-400} ${AHK:-4} $2 0 $(echo "${4:-0},1,10000,3,0,0" | cut -d, -f1-6 | tr ',' ' ') ${5:-0} 4096 $(echo "${6:-0},0" | cut -d, -f1-2 | tr ',' ' ') | tail -1
}
set -- ${BLOATS:-0 41000000 420000000}
run "$1" 0 1 > /dev/null
i=1
while [ $i -le "$N" ]; do
    seed=1
    [ "${SEEDS:-same}" = rot ] && seed=$i
    for bloat in ${BLOATS:-0 41000000 420000000}; do
        for nh in ${NOHOTS:-0}; do
            for adv in ${ADVS:-0}; do
              for sp in ${SPLITS:-0}; do
                for tl in ${TAILS:-0}; do
                out=$(run $bloat $nh $seed $adv $sp $tl)
                echo "round=$i nohot=$nh advs=$adv split=$sp tails=$tl $out"
                echo "$out" >> "$T/runs.$bloat.$nh.$adv.$sp.$tl"
                done
              done
            done
        done
    done
    i=$((i + 1))
done
for bloat in ${BLOATS:-0 41000000 420000000}; do
    for nh in ${NOHOTS:-0}; do
      for adv in ${ADVS:-0}; do
        for sp in ${SPLITS:-0}; do
        for tl in ${TAILS:-0}; do
        awk -v bloat=$bloat -v nh=$nh -v adv=$adv -v sp=$sp -v tl=$tl '
          { for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] } r[NR] = v["root_ms_med"]; c[NR] = v["cpu_us_tx"]; h[NR] = v["hashes_tx"]; s[NR] = v["skew_k"]; m[NR] = v["cpu_w_max_us_tx"]; p[NR] = v["p90"]; ch[NR] = v["close_h"]; hw[NR] = v["hashes_write_k"]; ctl = ctl (NR > 1 ? "," : "") v["ctl_us"] }
          function med(a, n,   i, j, t, b) { for (i = 1; i <= n; i++) b[i] = a[i]; for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (b[j] + 0 < b[i] + 0) { t = b[i]; b[i] = b[j]; b[j] = t } return b[int((n + 1) / 2)] " (" b[1] "-" b[n] ")" }
          END { print "r3_bench summary bloat=" bloat " nohot=" nh " advs=" adv " split=" sp " tails=" tl " N=" NR " root_ms_med=" med(r, NR) " p90=" med(p, NR) " cpu_us_tx=" med(c, NR) " cpu_w_max_us_tx=" med(m, NR) " skew_k=" med(s, NR) " hashes_tx=" med(h, NR) " hashes_write_k=" med(hw, NR) " close_h=" med(ch, NR) " ctl_us=" ctl }' "$T/runs.$bloat.$nh.$adv.$sp.$tl"
        done
        done
      done
    done
done

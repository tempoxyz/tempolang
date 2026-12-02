#!/bin/sh
# r3 over a real datadir v2 (store/v3_r3p.tl, disk3's provider) under
# first-touch writes into big tries (store/drivers/r3_cold_bench.tl): the
# per-write cost of revealing v2's buckets, which grows with the leaves per
# bucket (a 100 GiB state's ~390, at bucket depth 5, against ~40 at 10 GiB).
#
#   sh scripts/engine/r3_cold_bench.sh [N]       N rounds (default 3)
#
# Makes a dump of OWNERS owners (2: 0x20c0..00 and ..01) of PAIRS slots each
# (25,600,000: bucket depth 4 at TL_V2_BUCKET 512, ~390 leaves a bucket, the
# 100 GiB shape's leaves per bucket at depth 5; 65,536 buckets an owner, so
# the measured writes stay first touches) and imports it once per bucket
# size in BUCKETS ("512 32": 32 gives depth 5 and ~24 leaves a bucket, the
# 100 GiB shape at depth 6); DATA keeps them across runs (a directory).
# Then per round, interleaved: each bucket size with the provider as it is
# (OFFS "3 0": v3p_pmode 3, the provider before its kept buckets, and 0) at
# COLDS cold writes a block ("490 4900": with R=3 workers, the per-worker
# load of a 2.6k-transaction block over 16 workers and of ten times that).
# Env: R (3), BLOCKS (12), HOT (hot writes per cold one, 2), PACE (ms a
# block, 330), FLUSH (4096), CHECK (1: r3's root against v2_root_pending
# every block), CPUS (taskset), BURST (1: a block's writes all after PACE ms
# of none, as xe's write set arrives), RVA (1: the block's keys hinted to r3
# at its start, store/r3.tl r3_hint). Hand numbers are ratios only. Needs about
# 2 * PAIRS * OWNERS * 100 bytes of disk per bucket size, and the dump.
set -u
cd "$(dirname "$0")/../.."
N=${1:-3}
T=$(cd "${TMPDIR:-/tmp}" && pwd)/r3cold.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
TLC=${TLC:-tests/store/tlc}
S=src-tl/store
L="src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/jit_map.tl src-tl/crypto/x86_jit.tl src-tl/crypto/keccak_jit.tl src-tl/x86dec.tl src-tl/crypto/jit_bound.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/v2_nrun.tl $S/ndb_ck_none.tl"
# shellcheck disable=SC2086
"$TLC" build0 $L $S/v2_file.tl $S/v2_wal_file.tl $S/uring.tl $S/v2_file_batch.tl src-tl/xe/xe_sys.tl $S/r3_sys.tl $S/r3.tl $S/r3x_none.tl $S/v3_r3p.tl $S/drivers/r3_cold_bench.tl -o "$T/cb" > /dev/null || { echo "r3_cold_bench build FAILED"; exit 1; }
D=${DATA:-$T}
mkdir -p "$D"
BUCKETS=${BUCKETS:-512 32}
OWNERS=${OWNERS:-2}
if [ ! -f "$D/dump.bin" ]; then
    sh scripts/harness/build-datadir.sh "$T/dt2" > /dev/null 2>&1 || { echo "datadir tool build FAILED"; exit 1; }
    sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$D/g.lines" 2> /dev/null || exit 1
    a=
    o=0
    while [ $o -lt "$OWNERS" ] && [ $o -lt 4 ]; do
        a="$a,0x20c000000000000000000000000000000000000$o"
        o=$((o + 1))
    done
    python3 -I tests/store/temposb_gen.py "$D/dump.bin" "${a#,}" "${PAIRS:-25600000}" --seed 11 || exit 1
    for b in $BUCKETS; do
        TL_V2_BUCKET=$b "$T/dt2" import "$D/b$b.v2" "$D/dump.bin" < "$D/g.lines" > /dev/null 2>&1 || { echo "import bucket $b FAILED"; exit 1; }
    done
fi
pin=
[ -n "${CPUS:-}" ] && pin="taskset -c $CPUS"
echo "r3_cold_bench head=$(git rev-parse --short HEAD 2>/dev/null) cores=$(nproc)"
i=1
while [ $i -le "$N" ]; do
    for b in $BUCKETS; do
        for off in ${OFFS:-3 0}; do
            for c in ${COLDS:-490 4900}; do
                out=$(cd "$D" && $pin "$T/cb" "b$b.v2" ${R:-3} ${BLOCKS:-12} "$c" $((c * ${HOT:-2})) ${PACE:-330} $((i + 30)) ${FLUSH:-4096} ${CHECK:-0} "$off" "$OWNERS" ${BURST:-0} ${RVA:-0} | tail -1)
                echo "round=$i bucket=$b off=$off cold=$c $out"
            done
        done
    done
    i=$((i + 1))
done

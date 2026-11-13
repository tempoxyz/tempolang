#!/bin/bash
# Benchmark of src-tl/store/kv.tl (COW B+tree + WAL) on the simulated disk,
# or with KV_DEV=file on a real file (src-tl/store/filedisk.tl: pwrite,
# pread, and an fdatasync per commit batch and per checkpoint barrier; the
# file is KV_FILE, default $TMPDIR/kv_bench.<pid>.img, removed afterwards:
# put it on the disk you mean to measure). MODES picks modes (default
# "0 1 2 3"); GAP is mode 3's crash gap (default 100000). On a file, mode
# 3's power losses are process crashes (writes issued before the crash
# point stay), so canaries that need a lost unsynced write can't show.
# Usage: tests/store/kv_bench.sh [keys [batch [vlen [disk_mib [log_mib [pool]]]]]]
#   (defaults 1000000 1000 32 320 16 40000). Runs kv_bench modes 0 (load),
# 1 (load + keys random updates), 2 (load, checkpoint, restart, verify) and
# 3 (load under power losses) and prints puts/s and ms per commit from wall
# time (the language has no clock; numbers include the simulated disk's
# memcpys and the driver's key/value generation).
set -eu
cd "$(dirname "$0")/../.."
TLC=${TLC:-target/release/tlc}
K=${1:-1000000}; B=${2:-1000}; V=${3:-32}; D=${4:-320}; L=${5:-16}; P=${6:-40000}
OUT=${TMPDIR:-/tmp}/kv_bench.$$
KV_DEV=${KV_DEV:-sim}
case $KV_DEV in
    sim) SD=src-tl/store/simdisk.tl; FILE= ;;
    file) SD=src-tl/store/filedisk.tl; FILE=${KV_FILE:-${TMPDIR:-/tmp}/kv_bench.$$.img} ;;
    *) echo "KV_DEV must be sim or file"; exit 2 ;;
esac
GAP=${GAP:-100000}
"$TLC" build0 src-tl/rt.tl src-tl/store/kv_rng.tl "$SD" \
    src-tl/store/kv.tl src-tl/store/drivers/kv_bench.tl -o "$OUT" >/dev/null
fail=0
echo "kv_bench disk=$KV_DEV${FILE:+ file=$FILE}"
for m in ${MODES:-0 1 2 3}; do
    s=$(date +%s%N)
    res=$("$OUT" $K $B $V $m $D $L $P $K $GAP 0 $FILE) || { echo "kv_bench mode $m failed: $res"; fail=1; continue; }
    ms=$(( ($(date +%s%N) - s) / 1000000 ))
    commits=$(printf '%s\n' "$res" | tr ' ' '\n' | sed -n 's/^commits=//p')
    ops=$K; [ $m = 1 ] && ops=$((2 * K))
    echo "$res"
    echo "  wall_ms=$ms puts_per_s=$(( ops * 1000 / (ms + 1) )) ms_per_commit_x1000=$(( ms * 1000 / (commits + 1) ))"
done
rm -f "$OUT" ${FILE:+"$FILE"}
exit $fail

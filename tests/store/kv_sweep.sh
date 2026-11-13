#!/bin/sh
# Per-seed sweep of kv_dst for crashes (non-zero exit without a violation
# line, e.g. a segfault or an exit code) and violations, one process per
# seed. Usage: tests/store/kv_sweep.sh mode seeds [first] -- driver args
# after the mode: ckpt fsync rot mis partial rec gap gapmask strict [pool]
# (defaults "50 20 10 10 50 33 50 7 1"). JOBS processes in parallel.
set -eu
cd "$(dirname "$0")/../.."
TLC=${TLC:-target/release/tlc}
KV=${KV:-src-tl/store/kv.tl}
M=${1:-7}
N=${2:-200}
F=${3:-1}
ARGS=${SWEEP_ARGS:-50 20 10 10 50 33 50 7 1}
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 1)}
OUT=${TMPDIR:-/tmp}/kv_sweep.$$
"$TLC" build0 src-tl/rt.tl src-tl/store/kv_rng.tl src-tl/store/simdisk.tl "$KV" src-tl/store/drivers/kv_dst.tl -o "$OUT" >/dev/null
trap 'rm -f "$OUT"' EXIT
seq "$F" $((F + N - 1)) | xargs -P "$JOBS" -I{} sh -c '
    o=$("$0" 1 2000 '"$M"' {} '"$ARGS"' 2>&1); rc=$?
    v=$(printf "%s\n" "$o" | grep "^violation" | head -n 1)
    [ $rc != 0 ] && [ -z "$v" ] && echo "crash mode='"$M"' seed={} rc=$rc"
    [ -n "$v" ] && echo "$v"
    true' "$OUT"
echo "kv_sweep mode=$M seeds=$N first=$F done"

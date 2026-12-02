#!/bin/sh
# The NDB root worker (src-tl/store/ndb_root.tl, docs/engine/ndb.md (b)):
# src-tl/tests/ndr_dst.tl against store/mpt.tl's root of the same slots
# from scratch, every block: a base of N slots through the seam
# ndb_base_at (empty cells skipped), BLOCKS blocks of OPS random writes
# (overwrites, new slots, deletes, same-value writes, deletes of slots never
# written, values of 1..32 bytes) with a wipe in the middle block, at
# hash-ahead intervals TL_NDR_FLUSH 0 (closes only), 1 and 8192 and a few
# between; roots read at once or one block behind and by a forked child,
# the first root NDR's 64 entries no longer hold (NdrErr.Old), the worker's
# leaf count, a second worker over an empty base and its death (NdrErr.Dead,
# no hang), the producer's large mappings left out of the fork (skipped >
# 0: store/mpt.tl's, all but its scratch stack). The canary (TL_NDR_CAN=1,
# and the driver's CAN argument: every 7th root posted a bit off) must
# fail.
# Usage: sh tests/store/ndr.sh [N] [BLOCKS] [OPS]   (defaults 20000 80 500;
# the full run is 200000 200 2000)
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
N=${1:-20000}
BLOCKS=${2:-80}
OPS=${3:-500}
T=${TMPDIR:-/tmp}/tl-store-ndr.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
# shellcheck disable=SC2046
"$TLC" build0 $(bash scripts/list.sh src-tl/tests/ndr_dst.files | sed 's|^|src-tl/|') -o "$T/dst" >/dev/null || { echo "ndr build FAILED"; exit 1; }
fail=0
runs=0
for s in 1 2 3; do
    for f in 0 1 8192 $((s * 37)); do
        out=$(timeout 1800 "$T/dst" $s "$N" "$BLOCKS" $f 0 "$OPS" 2>&1); rc=$?
        runs=$((runs + 1))
        case "$out" in *" bad=0 "*" base=1 child=1 "*" restart=1 empty=1 dead=1 skipped="[1-9]*) [ $rc -eq 0 ] || { echo "ndr FAIL rc=$rc seed=$s flush=$f: $out"; fail=1; } ;; *) echo "ndr FAIL rc=$rc seed=$s flush=$f: $out"; fail=1 ;; esac
        [ "$BLOCKS" -le 64 ] || case "$out" in *" old=1 "*) ;; *) echo "ndr FAIL old root not refused seed=$s flush=$f: $out"; fail=1 ;; esac
    done
done
# the canary: through the driver's argument, and through TL_NDR_CAN (read
# by ndr_init; the driver's knobs left to the environment)
for f in 0 8192; do
    out=$(timeout 600 "$T/dst" 1 2000 20 $f 1 300 2>&1); rc=$?
    case "$out" in *" bad=0 "*) echo "ndr FAIL canary (flush $f) was not caught: $out"; fail=1 ;; *) [ $rc -eq 1 ] || { echo "ndr FAIL canary (flush $f) rc=$rc: $out"; fail=1; } ;; esac
done
out=$(TL_NDR_CAN=1 timeout 600 "$T/dst" 2 2000 20 2>&1); rc=$?
case "$out" in *" can=1 "*" bad=0 "*|*" can=0 "*) echo "ndr FAIL canary (TL_NDR_CAN=1) was not caught: $out"; fail=1 ;; *) [ $rc -eq 1 ] || { echo "ndr FAIL canary (TL_NDR_CAN=1) rc=$rc: $out"; fail=1; } ;; esac
[ $fail -eq 0 ] && echo "ndr: ok ($runs runs of $N slots and $BLOCKS blocks of $OPS writes against store/mpt.tl's root from scratch, flush 0, 1, 8192 and between; 3 canary runs caught)" || echo "ndr: FAILED"
exit $fail

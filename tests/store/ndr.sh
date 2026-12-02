#!/bin/sh
# The NDB root workers (src-tl/store/ndb_root.tl, docs/engine/ndb.md (b)):
# src-tl/tests/ndr_dst.tl against store/mpt.tl's root of the same slots
# from scratch, every block, at TL_NDB_W 1, 2, 4 and 16 workers: a base of
# N slots through the seam ndb_base_at (empty cells skipped), BLOCKS blocks
# of OPS random writes (overwrites, new slots, deletes, same-value writes,
# deletes of slots never written, values of 1..32 bytes) with a wipe in the
# middle block, at hash-ahead intervals TL_NDR_FLUSH 0 (closes only), 1 and
# 8192 and a few between; roots read at once or one block behind and by a
# forked child, the first root the 64 entries no longer hold (NdrErr.Old),
# the workers' leaf count, a second set over an empty base and the death of
# one of its workers (NdrErr.Dead, no hang), the producer's large mappings
# left out of the forks (skipped > 0: store/mpt.tl's, all but its scratch
# stack). Tiny tries at every worker count: bases of 0 to 3 slots and 1 to
# 3 writes a block (tries of 0, 1, 2 and a few keys, emptied and wiped),
# with every key under one first byte (one nibble's subtrie a leaf or an
# extension), under one first nibble (a leaf or a branch), under two, or
# anywhere. The canary (TL_NDR_CAN=1, and the driver's CAN argument: every
# 7th root posted a bit off) must fail at every worker count.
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
# LIST=ndr3_dst: the same driver over the root engine on r3
# (store/ndb_r3.tl: one relay, TL_NDB_W r3 workers, so the driver's w= is 1)
LIST=${LIST:-ndr3_dst}
"$TLC" build0 $(bash scripts/list.sh src-tl/tests/$LIST.files | sed 's|^|src-tl/|') -o "$T/dst" >/dev/null || { echo "ndr build FAILED"; exit 1; }
fail=0
runs=0
tiny=0
cans=0
# one checked run: W, then the driver's arguments; its line must say all held
chk() {
    w=$1
    shift
    out=$(TL_NDB_W=$w timeout 1800 "$T/dst" "$@" 2>&1); rc=$?
    runs=$((runs + 1))
    # over r3 (LIST=ndr3_dst) one relay holds the engine and the test's
    # process has no large mapping to leave out but the arena it keeps
    pat=" restart=1 empty=1 dead=1 skipped=[1-9]* w=$w "
    [ "$LIST" = ndr_dst ] || pat=" restart=1 empty=1 dead=1 skipped="
    case "$out" in *" bad=0 "*" base=1 child=1 "*$pat*) [ $rc -eq 0 ] || { echo "ndr FAIL rc=$rc w=$w args=$*: $out"; fail=1; } ;; *) echo "ndr FAIL rc=$rc w=$w args=$*: $out"; fail=1 ;; esac
    [ "$3" -le 64 ] || case "$out" in *" old=1 "*) ;; *) echo "ndr FAIL old root not refused w=$w args=$*: $out"; fail=1 ;; esac
}
for w in 1 2 4 16; do
    for s in 1 2 3; do
        for f in 0 1 8192 $((s * 37)); do
            chk $w $s "$N" "$BLOCKS" $f 0 "$OPS"
        done
    done
    # tiny tries: SEED N BLOCKS FLUSH CAN OPS MODE NIB
    for a in "1 0 70 0 0 1 0 1000" "2 1 70 1 0 1 0 1000" "3 2 70 8192 0 2 0 1000" \
             "4 0 70 0 0 1 0 90" "5 1 70 1 0 2 0 90" "6 2 70 8192 0 3 0 90" \
             "7 0 70 0 0 2 0 261" "8 2 70 1 0 2 0 256" "9 3 70 8192 0 3 0 271" \
             "10 0 70 0 0 3 0 300" "11 2 70 1 0 2 0 300" "12 3 70 8192 0 1 0 300"; do
        # shellcheck disable=SC2086
        chk $w $a
        tiny=$((tiny + 1))
    done
    # the canary: through the driver's argument, and through TL_NDR_CAN
    # (read by ndr_init; the driver's knobs left to the environment)
    for f in 0 8192; do
        out=$(TL_NDB_W=$w timeout 600 "$T/dst" 1 2000 20 $f 1 300 2>&1); rc=$?
        cans=$((cans + 1))
        case "$out" in *" bad=0 "*) echo "ndr FAIL canary (w $w, flush $f) was not caught: $out"; fail=1 ;; *) [ $rc -eq 1 ] || { echo "ndr FAIL canary (w $w, flush $f) rc=$rc: $out"; fail=1; } ;; esac
    done
    out=$(TL_NDB_W=$w TL_NDR_CAN=1 timeout 600 "$T/dst" 2 2000 20 2>&1); rc=$?
    cans=$((cans + 1))
    case "$out" in *" can=1 "*" bad=0 "*|*" can=0 "*) echo "ndr FAIL canary (w $w, TL_NDR_CAN=1) was not caught: $out"; fail=1 ;; *) [ $rc -eq 1 ] || { echo "ndr FAIL canary (w $w, TL_NDR_CAN=1) rc=$rc: $out"; fail=1; } ;; esac
done
if [ "$LIST" = ndr3_dst ]; then
    out=$(TL_NDB_W=2 timeout 600 "$T/dst" 1 0 2 8192 0 70000 4 2>&1); rc=$?
    runs=$((runs + 1))
    case "$out" in *" part_a=1 "*" spill_clean=1 "*" bad=0 "*) [ $rc -eq 0 ] || { echo "ndr FAIL spill rc=$rc: $out"; fail=1; } ;; *) echo "ndr FAIL spill rc=$rc: $out"; fail=1 ;; esac
fi
[ $fail -eq 0 ] && echo "ndr ($LIST): ok ($runs runs at 1, 2, 4 and 16 workers against store/mpt.tl's root from scratch: $((runs - tiny)) of $N slots and $BLOCKS blocks of $OPS writes at flush 0, 1, 8192 and between, $tiny of tiny tries; $cans canary runs caught)" || echo "ndr: FAILED"
exit $fail

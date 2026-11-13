#!/bin/sh
# State-root throughput of src-tl/store/trie_db.tl on kv.tl over a real
# file (src-tl/store/filedisk.tl; ROOT_DEV=sim for simdisk), driven by
# src-tl/store/drivers/root_bench.tl: load accounts (every Cth a contract
# with slots_avg storage slots on average), then blocks of random account
# and slot writes, each block's incremental root and commit timed; then
# checkpoint, process crash, reopen and the root from the stored nodes.
# Usage: sh tests/store/root_bench.sh [accounts [blocks [updates [contract_every
#   [slots_avg [pool [disk_mib [log_mib [lazy]]]]]]]]]
# With no arguments it is the correctness check run.sh runs: 20000
# accounts, the last incremental root and the reopened root against the
# from-scratch root over the stored leaves (td_full_root, every stored
# node rebuilt), then the same with trie_db's canary 1 (a stale stored
# hash), which must be caught. With accounts <= 100000 the from-scratch
# check runs too (CHECK=0 skips it). Exits non-zero on any mismatch. The
# file is ROOT_FILE (default $TMPDIR/root_bench.<pid>/rb.img), removed after.
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
N=${1:-20000}; B=${2:-20}; U=${3:-2000}; C=${4:-10}; M=${5:-50}
P=${6:-40000}; D=${7:-1024}; L=${8:-64}; LAZY=${9:-0}
CHUNK=${CHUNK:-2000}
T=${TMPDIR:-/tmp}/root_bench.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
case ${ROOT_DEV:-file} in
    sim) SD=$S/simdisk.tl; FILE= ;;
    file) SD=$S/filedisk.tl; FILE=${ROOT_FILE:-$T/rb.img} ;;
    *) echo "ROOT_DEV must be sim or file"; exit 2 ;;
esac
"$TLC" build0 src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/mpt_mem.tl \
    $S/lines.tl $S/kv_rng.tl "$SD" $S/kv.tl $S/tdb_kv.tl $S/trie_db.tl $S/drivers/root_bench.tl \
    -o "$T/root_bench" >/dev/null || { echo "root_bench build FAILED"; exit 1; }
CHECK=${CHECK:-1}; [ "$N" -gt 100000 ] && CHECK=0
fail=0
out=$("$T/root_bench" $N $C $M $B $U $CHUNK $P $D $L $CHECK $LAZY $FILE); rc=$?
echo "$out"; [ $rc -eq 0 ] || { echo "root_bench FAILED rc=$rc"; fail=1; }
rm -f ${FILE:+"$FILE"}
if [ $# -eq 0 ]; then
    out=$("$T/root_bench" 5000 $C $M 5 500 $CHUNK $P $D $L 2 0 $FILE); rc=$?
    m=$(printf '%s\n' "$out" | tr ' ' '\n' | sed -n 's/^mismatches=//p')
    if [ $rc -ne 0 ] && [ "${m:-0}" != 0 ]; then echo "root_bench canary caught: mismatches=$m"
    else echo "root_bench FAIL canary not caught: $out"; fail=1; fi
    rm -f ${FILE:+"$FILE"}
fi
[ $fail -eq 0 ] && echo "root_bench: ok" || echo "root_bench: FAILED"
exit $fail

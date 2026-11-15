#!/bin/sh
# Persistent state checks (src-tl/store/state_kv.tl over trie_db.tl): the
# crash DST (power loss at random disk ops, mid-commit and mid-checkpoint;
# recovery must hold exactly k committed blocks, k in {acked, acked + 1},
# with the model's state and roots, and trie_db's root from scratch over
# the stored leaves equal to the model's after every block and reopen),
# with destroys and EIP-161 deletes (one more seed with partial writes and
# recovery itself cut, then a clean power loss after it); its canaries (each must be caught:
# 1 split commit, 2 zero slots kept, 3 code lost, 4 destroy not wiped,
# kv 1 no fsync), and every genesis root of tests/store/vectors/state_roots.txt
# (mainnet, sepolia, holesky, Tempo presto/moderato) through the persisted
# path: commit, power cycle, reopen, a block on top, reopen.
# Usage: sh tests/store/state_crash.sh [scenarios [seeds]]
#   (defaults 40 2; TLC selects the compiler, default tests/store/tlc, the seed)
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
SCEN=${1:-40}
SEEDS=${2:-2}
T=${TMPDIR:-/tmp}/tl-store-crash.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
V=tests/store/vectors
"$TLC" build0 src-tl/rt.tl src-tl/exec/span.tl src-tl/lib/json.tl $S/drivers/genesis_vec.tl -o "$T/genesis_vec" >/dev/null || { echo "state_crash build genesis_vec FAILED"; exit 1; }
"$TLC" build0 src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/mpt_mem.tl $S/state_root.tl $S/lines.tl $S/kv_rng.tl \
    $S/simdisk.tl $S/kv.tl $S/tdb_kv.tl $S/trie_db.tl $S/state.tl $S/state_kv.tl $S/drivers/state_crash.tl -o "$T/state_crash" >/dev/null || { echo "state_crash build FAILED"; exit 1; }
run() { i=0; while :; do "$@" && return 0; rc=$?; { [ $rc -ne 126 ] || [ $i -ge 5 ]; } && return $rc; i=$((i+1)); sleep 0.2; done; }
num() { printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
fail=0
surv=0; crashes=0
s=1
while [ $s -le $SEEDS ]; do
    out=$(run "$T/state_crash" dst $SCEN $s 0); rc=$?
    echo "$out" | tail -n 3 | sed 's/^/state_crash /'; [ $rc -eq 0 ] || fail=1
    last=$(echo "$out" | tail -n 1)
    surv=$((surv + $(num survived "$last"))); crashes=$((crashes + $(num crashes "$last")))
    s=$((s+1))
done
# partial writes (50%) and recovery cut at one of its first ops (50%),
# then a clean power loss that must reopen to the same block
out=$(run "$T/state_crash" dst $SCEN $((SEEDS + 1)) 0 0 50 50); rc=$?
echo "$out" | tail -n 3 | sed 's/^/state_crash /'; [ $rc -eq 0 ] || fail=1
last=$(echo "$out" | tail -n 1)
surv=$((surv + $(num survived "$last"))); crashes=$((crashes + $(num crashes "$last")))
echo "state_crash crash scenarios survived: $surv of $crashes"
for c in "1 0" "2 0" "3 0" "4 0" "0 1"; do
    set -- $c
    out=$(run "$T/state_crash" dst 20 1 $1 $2 | tail -n 1)
    m=$(num violations "$out")
    if [ "${m:-0}" = 0 ]; then echo "state_crash FAIL canary state=$1 kv=$2 not caught"; fail=1; else echo "state_crash canary state=$1 kv=$2 caught: violations=$m"; fi
done
while read -r name root; do
    [ "$root" = unknown ] && continue
    run "$T/genesis_vec" "$root" < $V/$name.json > "$T/$name.lines" || { echo "state_crash genesis $name: convert FAILED"; fail=1; continue; }
    out=$(run "$T/state_crash" genesis < "$T/$name.lines"); rc=$?
    echo "state_crash reopen $name: $out"; [ $rc -eq 0 ] || fail=1
done < $V/state_roots.txt
[ $fail -eq 0 ] && echo "state_crash: all ok" || echo "state_crash: FAILED"
exit $fail

#!/bin/sh
# trie_db.tl checks (persisted incremental state root over kv.tl): the
# genesis roots through the persisted path, the trie DST (every root vs a from-scratch MPT over the model, stored leaves
# recomputed, every stored branch node rebuilt and compared), its canaries
# (each must be caught) and the crash DST on simdisk.
# Usage: sh tests/store/trie_db_dst.sh [blocks [maxops [seeds [crash_seeds]]]]
#   (defaults 200 40 2 2; TLC selects the compiler, KV the store)
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
KV=${KV:-src-tl/store/kv.tl}
BLOCKS=${1:-200}
MAXOPS=${2:-40}
SEEDS=${3:-2}
CSEEDS=${4:-2}
T=${TMPDIR:-/tmp}/tl-store-triedb.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
"$TLC" build0 src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/mpt_mem.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl "$KV" \
    $S/tdb_kv.tl $S/trie_db.tl $S/drivers/trie_db_dst.tl -o "$T/trie_db_dst" >/dev/null || { echo "trie_db build FAILED"; exit 1; }
run() { i=0; while :; do "$@" && return 0; rc=$?; { [ $rc -ne 126 ] || [ $i -ge 5 ]; } && return $rc; i=$((i+1)); sleep 0.2; done; }
fail=0
"$TLC" build0 src-tl/rt.tl src-tl/exec/span.tl src-tl/lib/json.tl $S/drivers/genesis_vec.tl -o "$T/genesis_vec" >/dev/null || { echo "trie_db build genesis_vec FAILED"; exit 1; }
while read -r name root; do
    [ "$root" = unknown ] && continue
    run "$T/genesis_vec" "$root" < tests/store/vectors/$name.json > "$T/$name.lines" || { echo "trie_db genesis $name: convert FAILED"; fail=1; continue; }
    out=$(run "$T/trie_db_dst" genesis < "$T/$name.lines"); rc=$?
    echo "trie_db genesis $name: $out"; [ $rc -eq 0 ] || fail=1
done < tests/store/vectors/state_roots.txt
s=1
while [ $s -le $SEEDS ]; do
    out=$(run "$T/trie_db_dst" dst $BLOCKS $MAXOPS $s 0); rc=$?
    echo "$out" | tail -n 3 | sed 's/^/trie_db /'; [ $rc -eq 0 ] || fail=1
    s=$((s+1))
done
s=1
while [ $s -le $CSEEDS ]; do
    out=$(run "$T/trie_db_dst" crash $BLOCKS $MAXOPS $s); rc=$?
    echo "$out" | tail -n 3 | sed 's/^/trie_db /'; [ $rc -eq 0 ] || fail=1
    s=$((s+1))
done
# and one more crash seed where interrupted writes leave a prefix half the time
out=$(run "$T/trie_db_dst" crash $BLOCKS $MAXOPS $((CSEEDS + 1)) 0 50); rc=$?
echo "$out" | tail -n 3 | sed 's/^/trie_db partial /'; [ $rc -eq 0 ] || fail=1
for c in 1 2 3 4; do
    out=$(run "$T/trie_db_dst" dst 60 $MAXOPS 1 $c | tail -n 1)
    m=$(printf '%s\n' "$out" | tr ' ' '\n' | sed -n 's/^mismatches=//p')
    if [ "${m:-0}" = 0 ]; then echo "trie_db FAIL canary $c not caught"; fail=1; else echo "trie_db canary $c caught: mismatches=$m"; fi
done
# one root over 300,000 new keys: past the initial item (262,144) and
# node-update (8 MiB) buffers, which must grow (trie_db.tl td_grow) and
# give the streaming builder's root (a fixed cap halted here: exit 94)
out=$(run "$T/trie_db_dst" wide 300000); rc=$?
echo "trie_db $out"
case " $out " in
    *" equal=1 "*) ;;
    *) echo "trie_db FAIL wide: roots differ or no result (rc $rc)"; fail=1 ;;
esac
ic=$(printf '%s\n' "$out" | tr ' ' '\n' | sed -n 's/^icap=//p')
pc=$(printf '%s\n' "$out" | tr ' ' '\n' | sed -n 's/^pcap=//p')
if [ "${ic:-0}" -le 262144 ] || [ "${pc:-0}" -le 8388608 ]; then echo "trie_db FAIL wide: buffers did not grow (icap ${ic:-?} pcap ${pc:-?})"; fail=1; fi
[ $fail -eq 0 ] && echo "trie_db: all ok" || echo "trie_db: FAILED"
exit $fail

#!/bin/sh
# Engine API v0 (src-tl/store/eng.tl) tests over simdisk, against a model:
#   eng_dst d: random blocks (puts, slot deletes, del_account wipes and
#     re-creates, code, meta, staged roots, aborts, reopens); after every
#     commit the root equals the from-scratch root (state_root.tl) and every
#     read matches the model
#   eng_dst c: power loss at random disk ops; after eng_open the state is the
#     model at k with acked <= k <= acked + 1
#   eng_dst b: bulk import in random order, with duplicate keys (the larger
#     value wins) and zero values, through tiny sorters (several sorted runs
#     per sorter, merged) vs the from-scratch root and the staged path, every
#     read and kv_verify; then incremental blocks, del_account, reopens and
#     kv_verify on the imported store; power loss during imports: eng_open
#     returns 5 (or the import is whole)
#   eng_dst l: unfinalized block layers: random chains of eng_stage_end
#     layers, forks (eng_drop_after), finalization (eng_commit(k) of a random
#     layer, or of a block above the newest), del_account inside layers,
#     reopens (layers are RAM only); after every stage_end eng_root_at(b) is
#     the model's from-scratch root at b, and the reads at a layer
#     (eng_account_at, eng_slot_at, eng_code_at, eng_has_slots_at) match
#     the model at that block; after a commit (and a reopen) the committed
#     state, eng_has_slots and the layer count match the model
#   eng_dst k: power loss at a random disk op during eng_commit(k) over a
#     chain of layers: after eng_open Meta names the previous commit or k
#     (whole= and fresh= count each), never anything between, and the state
#     is the model at that block
#   eng_dst o: O(block): 128 layers of 4 writes over 256 accounts with no
#     finalization; the trie reads and items each eng_stage_end makes,
#     averaged over the first and last quarter (items_first, items_last),
#     must not grow with the chain (last <= 1.5 x first + 10)
#   eng_dst p: the layers' pool (eng_config_layers(1)) fills: stage_end
#     returns 9 with the block still staged, eng_commit of half the layers
#     frees it, the block then stages
#   canaries: 1 del_account skips the storage wipe, 2 a re-created account's
#     storage root over stale storage, 3 kv commits without fsync (crash),
#     4 an import keeps the smaller of duplicate keys, 5 kv's bulk build
#     drops each table's last partial leaf page, 6 a layer view reads
#     through the layers' deletes (a stage_end over the layer below ignores
#     its deletes), 7 a layer view ignores del_account wipe markers, 8 a
#     new slot of a stored account gets no preimage (eng_stage_recs puts a
#     preimage only for records not stored before: iteration's raw keys)
#   eng_open_bench: reopens that file twice to the same root and refuses a
#   missing one (the storage scorecard's eng.tl startup).
#   eng_bench: a 50k-entry bulk import into a real file (filedisk +
#     eng_file.tl: lock, reopen, root vs from-scratch)
# Usage: sh tests/store/eng_dst.sh [BLOCKS] [SEEDS] [SCENARIOS]
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
BLOCKS=${1:-60}
SEEDS=${2:-3}
SCEN=${3:-30}
T=${TMPDIR:-/tmp}/tl-store-eng.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
BASE="src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/mpt_mem.tl $S/state_root.tl $S/lines.tl $S/kv_rng.tl"
"$TLC" build0 $BASE $S/simdisk.tl $S/kv.tl $S/trie_db.tl $S/eng.tl $S/eng_layers.tl $S/eng_sim.tl $S/drivers/eng_dst.tl -o "$T/eng_dst" >/dev/null || { echo "eng_dst build FAILED"; exit 1; }
"$TLC" build0 $BASE $S/filedisk.tl $S/kv.tl $S/trie_db.tl $S/eng.tl $S/eng_layers.tl $S/eng_file.tl $S/drivers/eng_bench.tl -o "$T/eng_bench" >/dev/null || { echo "eng_bench build FAILED"; exit 1; }
"$TLC" build0 $BASE $S/filedisk.tl $S/kv.tl $S/trie_db.tl $S/eng.tl $S/eng_layers.tl $S/eng_file.tl $S/drivers/eng_open_bench.tl -o "$T/eng_open_bench" >/dev/null || { echo "eng_open_bench build FAILED"; exit 1; }
run() { i=0; while :; do "$@" && return 0; rc=$?; { [ $rc -ne 126 ] || [ $i -ge 5 ]; } && return $rc; i=$((i+1)); sleep 0.2; done; }
num() { printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
fail=0
s=1
while [ $s -le $SEEDS ]; do
    for m in "d $s $BLOCKS" "c $s $SCEN" "b $s" "l $s $BLOCKS" "k $s $SCEN"; do
        out=$(run "$T/eng_dst" $m); rc=$?
        echo "$out" | tail -n 2
        [ $rc -eq 0 ] || { echo "eng_dst FAIL $m rc=$rc"; fail=1; }
    done
    s=$((s+1))
done
for m in "o 1 128" "p 1"; do
    out=$(run "$T/eng_dst" $m); rc=$?
    echo "$out" | tail -n 2
    [ $rc -eq 0 ] || { echo "eng_dst FAIL $m rc=$rc"; fail=1; }
done
for c in "d 1 60 1" "d 1 60 2" "d 2 60 2" "c 1 20 3" "b 1 4" "b 2 5" "l 1 60 6" "l 1 60 7" "k 1 20 6" "d 1 60 8" "d 2 60 8"; do
    out=$(run "$T/eng_dst" $c 2>&1); rc=$?
    m=$(num violations "$(echo "$out" | tail -n 1)")
    if [ $rc -eq 0 ] && [ "${m:-0}" = 0 ]; then echo "eng_dst FAIL canary '$c' not caught"; fail=1; else echo "eng_dst canary '$c' caught: rc=$rc violations=${m:-none}"; fi
done
out=$(run "$T/eng_bench" "$T/eng.img" 50000 256 5 64); rc=$?
echo "$out" | tail -n 1 | sed 's/^/eng_dst /'
[ $rc -eq 0 ] || { echo "eng_dst FAIL eng_bench rc=$rc"; fail=1; }
# eng_open_bench (scripts/storage/startup.sh's eng mode) opens that datadir
# twice to the same root, and refuses a missing one
o1=$(run "$T/eng_open_bench" "$T/eng.img" 64); r1=$?
o2=$(run "$T/eng_open_bench" "$T/eng.img" 64); r2=$?
echo "$o1" | sed 's/^/eng_dst /'
if [ $r1 -ne 0 ] || [ $r2 -ne 0 ] || [ -z "$(num root "$o1")" ] || [ "$(num root "$o1")" != "$(num root "$o2")" ]; then echo "eng_dst FAIL eng_open_bench rc=$r1/$r2"; fail=1; fi
if "$T/eng_open_bench" "$T/missing.img" 64 > /dev/null 2>&1; then echo "eng_dst FAIL eng_open_bench opened a missing datadir"; fail=1; fi
[ $fail -eq 0 ] && echo "eng_dst PASS"
exit $fail

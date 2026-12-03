#!/bin/sh
# The r3 root engine (src-tl/store/r3.tl, docs/engine/r3.md):
#  - DST (store/drivers/r3_dst.tl): random base states with keys random or
#    clustered under long shared prefixes (deep branches, extensions,
#    inline nodes), served by a provider over a frozen copy (summaries or
#    leaves); blocks of slot writes, same-value writes, deletes, new slots,
#    account updates, new, deleted and re-created accounts; every root
#    against store/mpt_mem.tl's root of the model from scratch, at R = 0
#    (inline) .. 16 workers, hashing at the close or every few writes
#    (hash-ahead depth cutoffs 0, 2, 5),
#    roots read at once or one block behind (pipelined closes);
#  - one-block runs of ~100k writes;
#  - v2 bucket records (BKD: the provider gives every trie that bucket
#    depth): each block's records checked against the model and every
#    bucket it touched covered; canaries 12-14 (none made, counts that never
#    change, records dropped) must fail;
#  - canaries 1..3 and 8 (a missed dirty bit, a stale extension reference,
#    a dropped export, the close skipping its walk of the hot leaves) must
#    fail, and 20 and 21 (a lazy child's stub on the wrong path, a repack
#    that drops a branch's packed references);
#  - churn: blocks of only writes, new slots and deletes (MASK 19) at 1 and
#    4 workers, so freed leaf units are made again at once with values of
#    other lengths (a leaf's bytes past its value are never hashed);
#  - the generated branch encoder (store/r3.tl r3_bmj) against its loop
#    byte for byte (store/drivers/r3_bmj_dst.tl: random branches of 0, 1,
#    2, 16 and 3..15 children, hashed and inline references of every
#    length, empty children in every position, the node at a page's end
#    before a PROT_NONE page, guard bytes around the message slot);
#    canaries 15 (a wrong word move) and 16 (a wrong long-header
#    threshold) must fail; and the generated leaf encoder (r3_lmj) against
#    r3_leaf_loop (random keys, depths 1..64, values of 1..176 bytes over
#    garbage tails, the leaf's 96 bytes before a PROT_NONE page, guard
#    bytes outside [49, 169)): canaries 17 (a wrong hex-prefix nibble) and
#    18 (the value a byte off) must fail; and r3_bown through the
#    generated batch loop (r3_bbj) against its own loop over copies of the
#    same branch jobs: canary 19 (a node left dirty) must fail;
#  - a close's exports read across close bn + 2 (r3_fork mode 11): the
#    readers' tag check (r3_tag_is) halts instead of returning another
#    block's record; canary 23 (the old writer) gives one
#  - the close number's wrap (WRAP 1): leaves hot in one close (written
#    twice) and written again 255, 256, 257, 511 and 512 closes later, 640
#    blocks with random operations around them, every root against the
#    model's, at R = 0 .. 16, hash-ahead on and off; canary 22 (a leaf's
#    count goes on from its 8-bit close number alone) must fail at close
#    259;
#  - long runs (RESTART, HOT): 2000 closes with restarts every 97 or 250
#    blocks over a base frozen afresh and 60-80% of picks from a hot set,
#    at 1, 4 and 16 workers; canary 90 (a restart over the old base) must
#    fail;
#  - eviction (EVICT): storage tries untouched since a lagging view's close
#    freed and loaded again, at 1, 4 and 16 workers, up to 2000 closes;
#    canaries 91 (the view kept) and 24 (the close ignored) must fail;
#    inside tries too (EVDEPTH: cold clean subtrees made stubs), also with
#    a target (EVTARGET: the oldest first, stopping part way), canary 30
#    (a subtree's last write ignored) must fail;
#  - the late pass (TAIL, TAILHOT; store/r3.tl r3_config_tail): a
#    hash-ahead pass before each block's predicted end, by records (TAIL > 1)
#    or adaptive (TAIL 1: timed from the last block's pace and the passes'
#    ns a write), with and without the hot leaves hashed in it, at R = 0 .. 16
#    and over the close number's wrap;
#  - the pinned genesis roots (tests/store/vectors/state_roots.txt:
#    mainnet, sepolia, holesky, tempo presto, moderato, dev) through
#    store/drivers/r3_lines.tl, inline and with 4 workers.
#  - the external owner (XO 1; store/r3.tl r3_config_xown mode Ext,
#    docs/engine/ndb.md (b)): account 0's storage written through the
#    model seam (store/r3x_model.tl), never held by the workers (the
#    run fails if the provider is asked about it), deleted and re-created in odd
#    seeds; every root and storage root the model's from scratch, inline
#    and at 1, 4 and 16 workers, with hash-ahead, lagged roots, bucket
#    records, regions, restarts and eviction; canary 93 (the seam's roots a
#    bit off) must fail.
#  - one producer (store/drivers/r3_fork.tl; docs/engine/r3.md "One
#    producer"): a child forked after r3 started calls each publish entry
#    with a token it makes itself (r3_slot, r3_acct, r3_delacct, r3_close,
#    r3_stop, r3_kill_all), inline and at 1, 4 and 16 workers: it halts in
#    r3_prod before writing anything, and the parent's later root is the
#    one a run without the child makes.
#    Re-fork (modes 8, 9; docs/engine/r3_bound.md): after a stop and
#    r3_rings_reset, a second forked process forks the workers
#    (r3_fork_workers) and they root both blocks again to the same root;
#    canary 9 (their r3 map made read-only, so they die) must fail
#    without hanging.
#  - waking (r3_fork modes 12 and 13; docs/engine/r3.md "Waiting and
#    waking"): with a 1 s futex backstop, a worker asleep on its empty ring
#    applies a single published record in under 250 ms (16 records, at 1,
#    2 and 4 workers), and the producer asleep on a full ring is woken by
#    the worker that frees it, with no sleep ended by the backstop while
#    work waited; canaries 27 (a publish never wakes) and 28 (a worker
#    never wakes the producer) must fail.
#  - madvise over the pool (r3_fork mode 14): r3_pw need not start on a
#    page, so r3s_madv advises the whole pages inside a span: the pool's
#    MADV_HUGEPAGE returns 0 (-22 on a kernel without THP), populate-ahead
#    returns 0 and faults its pages in, spans under a page make no call.
#  - proofs (PF 1, docs/engine/r3.md "Proofs"): after every root a batch
#    of eth_getProof paths (store/r3.tl r3_pf_add / r3_pf_run /
#    r3_pf_get: accounts present, deleted and absent, keys one nibble off a
#    present one, slots live, deleted and absent, storage tries of one
#    leaf), each against mpt_mem's nodes on that key's path in the model's
#    trie from scratch, byte for byte, with the root node's hash and the
#    leaf's value, over summaries, leaves and a mix (so through stubs,
#    lazy children and slots never loaded), inline and at 1..16 workers,
#    hash-ahead on and off, with bucket records and with the warm-up;
#    with regions (SPLIT 2) too, where a storage trie with a split slot
#    falls back to the tries (r3_pf_split); canary 29 (a path cut after a
#    branch) must fail.
#  - reveal ahead (HINT 1, 2; store/r3.tl r3_hint, docs/engine/r3.md
#    "Reveal ahead"): reveal-only hints between the operations and at each
#    block's start, from a random stream of their own (so the operations
#    are those of the same run without them): accounts live, deleted and
#    never made, slot keys live, deleted and of wiped tries, keys never
#    written under live owners and under owners with no account, keys one
#    nibble off a live one, and each DEL's destroyed keys right after it
#    (and again after a re-creation); HINT 2 with the workers' read-ahead
#    probing them too. Every root, storage root and bucket record the
#    model's, inline and at 1..16 workers, hashing at the close or every
#    few writes, lagged roots, with restarts and a hot set, eviction (in
#    tries too),
#    regions (storage hints dropped), proofs, the warm-up, the late pass and
#    the close number's wrap; a run with hints and the same run without
#    make the same operations and both match the model at every block;
#    canary 31 (a hint writes its key as its own value) must fail.
# Usage: sh tests/store/r3_dst.sh [SEEDS] [BLOCKS]
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
SEEDS=${1:-12}
BLOCKS=${2:-20}
T=${TMPDIR:-/tmp}/tl-store-r3.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
C="src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/crypto/jit_map.tl src-tl/crypto/x86_jit.tl src-tl/crypto/keccak_jit.tl src-tl/x86dec.tl src-tl/crypto/jit_bound.tl src-tl/rlp.tl $S/mpt.tl $S/pages.tl"
# shellcheck disable=SC2086
"$TLC" build0 $C $S/mpt_mem.tl src-tl/xe/xe_sys.tl $S/r3_sys.tl $S/r3.tl $S/r3x_model.tl $S/drivers/r3_dst.tl -o "$T/dst" >/dev/null || { echo "r3 build (dst) FAILED"; exit 1; }
# shellcheck disable=SC2086
"$TLC" build0 $C src-tl/xe/xe_sys.tl $S/r3_sys.tl $S/r3.tl $S/r3x_none.tl $S/r3_nostore.tl $S/drivers/r3_lines.tl -o "$T/lines" >/dev/null || { echo "r3 build (lines) FAILED"; exit 1; }
# shellcheck disable=SC2086
"$TLC" build0 $(sed 's|^|src-tl/|' src-tl/tests/r3_fork.files) -o "$T/fork" >/dev/null || { echo "r3 build (fork) FAILED"; exit 1; }

"$TLC" build0 src-tl/rt.tl src-tl/exec/span.tl src-tl/lib/json.tl $S/drivers/genesis_vec.tl -o "$T/gv" >/dev/null || { echo "r3 build (genesis_vec) FAILED"; exit 1; }
# shellcheck disable=SC2086
"$TLC" build0 $C src-tl/xe/xe_sys.tl $S/r3_sys.tl $S/r3.tl $S/r3x_none.tl $S/r3_nostore.tl $S/drivers/r3_bmj_dst.tl -o "$T/bmj" >/dev/null || { echo "r3 build (bmj) FAILED"; exit 1; }
fail=0
runs=0
s=1
while [ $s -le "$SEEDS" ]; do
    for r in 0 1 2 3 4 5 8 16; do
        f=$(( (s + r) % 3 * 5 ))
        lv=$(( (s + r) % 3 ))
        lag=$(( (s + r / 2) % 2 ))
        set -- 0 2 5
        shift $(( (s * 2 + r) % 3 ))
        ahk=$1
        bkd=$(( (s + r) % 4 ))
        out=$(timeout 300 "$T/dst" $s "$BLOCKS" $r $f 0 1500 $lv $lag 0 $ahk $bkd 2>&1); rc=$?
        runs=$((runs + 1))
        case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*) [ $rc -eq 0 ] || { echo "r3 FAIL rc=$rc seed=$s R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL rc=$rc seed=$s R=$r flush=$f leaves=$lv lag=$lag ahk=$ahk bkd=$bkd: $out"; fail=1 ;; esac
    done
    s=$((s + 1))
done
# the warm-up (store/r3.tl r3_warm): 8 owners revealed and hashed in the
# workers' idle time while the blocks run, every root still the model's
for s in 1 2 3; do
    for r in 1 4 16; do
        out=$(timeout 300 "$T/dst" $s "$BLOCKS" $r 5 0 1500 $(( s % 3 )) 0 0 5 2 1 2>&1); rc=$?
        runs=$((runs + 1))
        case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*) [ $rc -eq 0 ] || { echo "r3 FAIL warm rc=$rc seed=$s R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL warm rc=$rc seed=$s R=$r: $out"; fail=1 ;; esac
    done
done
for a in "101 3 4 0" "102 3 0 0" "103 3 8 50000"; do
    set -- $a
    out=$(timeout 300 "$T/dst" $1 $2 $3 $4 0 100000 1 1 2>&1); rc=$?
    runs=$((runs + 1))
    case "$out" in *" bad=0 "*) [ $rc -eq 0 ] || { echo "r3 FAIL big rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL big rc=$rc ($a): $out"; fail=1 ;; esac
done
# proofs from the resident tries (PF 1): every proof against mpt_mem's
# walk of the model, through summaries, leaves and both (LEAVES 0..2)
npf=0
for s in 1 2 3 4 5 6; do
    for r in 0 1 2 4 8 16; do
        f=$(( (s + r) % 3 * 5 ))
        lv=$(( (s + r) % 3 ))
        out=$(timeout 300 "$T/dst" $s "$BLOCKS" $r $f 0 1500 $lv 0 0 2 $(( (s + r) % 4 )) $(( s % 2 )) 0 0 0 0 0 0 0 1 2>&1); rc=$?
        runs=$((runs + 1)); npf=$((npf + 1))
        case "$out" in *" bad=0 "*" pf="*" pfbad=0 "*) [ $rc -eq 0 ] || { echo "r3 FAIL pf rc=$rc seed=$s R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL pf rc=$rc seed=$s R=$r flush=$f leaves=$lv: $out"; fail=1 ;; esac
    done
done
# and with regions (SPLIT 2: a split or move at every close of 16 writes):
# a storage trie with a split slot falls back (pfsp), every other proof
# is the model's
for s in 1 2; do
    for r in 2 4 8; do
        lv=$(( (s + r) % 3 ))
        out=$(timeout 300 "$T/dst" $s 40 $r 0 0 1500 $lv 0 0 5 0 0 0 0 0 0 0 1 2 1 2>&1); rc=$?
        runs=$((runs + 1)); npf=$((npf + 1))
        case "$out" in *" bad=0 "*" pf="*" pfbad=0 "*" splits="*) [ $rc -eq 0 ] || { echo "r3 FAIL pf split rc=$rc seed=$s R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL pf split rc=$rc seed=$s R=$r leaves=$lv: $out"; fail=1 ;; esac
    done
done
# reveal ahead (HINT 1, 2): see the header
nhint=0
for s in 1 2 3 4; do
    for r in 0 1 2 4 8 16; do
        f=$(( (s + r) % 3 * 5 ))
        lv=$(( (s + r) % 3 ))
        lag=$(( (s + r / 2) % 2 ))
        bkd=$(( (s + r) % 4 ))
        h=$(( 1 + (s + r) % 2 ))
        out=$(timeout 300 "$T/dst" $s "$BLOCKS" $r $f 0 1500 $lv $lag 0 5 $bkd 0 0 0 0 0 0 0 0 0 0 0 0 0 $h 2>&1); rc=$?
        runs=$((runs + 1)); nhint=$((nhint + 1))
        case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" hints="[1-9]*) [ $rc -eq 0 ] || { echo "r3 FAIL hint rc=$rc seed=$s R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL hint rc=$rc seed=$s R=$r flush=$f leaves=$lv lag=$lag bkd=$bkd hint=$h: $out"; fail=1 ;; esac
    done
done
# with restarts and a hot set, eviction (whole tries, and inside tries with
# and without a target), regions, proofs, the warm-up with read-ahead, the
# late pass, the wrap, churn
for a in "1 2000 4 64 0 40 1 0 0 5 0 0 0 0 97 60 0 0 0 0 0 0 0 0 1" "2 300 4 64 0 300 2 0 0 5 2 0 0 0 0 60 4 1 0 0 0 0 3 0 1" "3 300 16 0 0 300 0 0 0 2 1 0 0 0 0 0 5 2 0 0 0 0 2 1000 2" "2 300 4 64 0 300 2 0 0 5 2 0 0 0 0 60 4 1 0 0 0 0 0 0 2" "3 60 4 3 0 1500 1 0 0 5 1 0 0 0 0 0 0 1 2 0 0 0 0 0 1" "4 20 8 0 0 1500 2 0 0 2 1 0 0 0 0 0 0 0 0 1 0 0 0 0 2" "5 20 4 5 0 1500 1 0 0 5 2 1 0 0 0 0 0 0 0 0 0 0 0 0 2" "6 20 4 5 0 1500 1 1 0 3 1 0 0 0 0 70 0 1 0 0 1 1 0 0 1" "7 640 4 3 0 30 1 0 0 5 1 0 0 1 0 0 0 0 0 0 0 0 0 0 1" "8 30 4 3 0 3000 1 0 19 5 0 0 0 0 0 0 0 0 0 0 0 0 0 0 2"; do
    out=$(timeout 600 "$T/dst" $a 2>&1); rc=$?
    runs=$((runs + 1)); nhint=$((nhint + 1))
    case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" hints="[1-9]*) [ $rc -eq 0 ] || { echo "r3 FAIL hint rc=$rc ($a): $out"; fail=1; } ;; *) echo "r3 FAIL hint rc=$rc ($a): $out"; fail=1 ;; esac
done
# the same run with hints and without: the same operations, the model's
# roots at every block in both
for r in 0 4; do
    o0=$(timeout 300 "$T/dst" 9 "$BLOCKS" $r 5 0 1500 1 0 0 5 2 0 0 0 0 0 0 0 0 0 0 0 0 0 0 2>&1); r0=$?
    o1=$(timeout 300 "$T/dst" 9 "$BLOCKS" $r 5 0 1500 1 0 0 5 2 0 0 0 0 0 0 0 0 0 0 0 0 0 1 2>&1); r1=$?
    k0=$(echo "$o0" | tr ' ' '\n' | grep -E '^(ops|ok|bad|accounts|slots)=' | tr '\n' ' ')
    k1=$(echo "$o1" | tr ' ' '\n' | grep -E '^(ops|ok|bad|accounts|slots)=' | tr '\n' ' ')
    nhint=$((nhint + 1))
    case "$o1" in *" bad=0 "*" hints="[1-9]*) [ $r0 -eq 0 ] && [ $r1 -eq 0 ] && [ "$k0" = "$k1" ] || { echo "r3 FAIL hint pair R=$r rc=$r0/$r1: [$k0] [$k1]"; fail=1; } ;; *) echo "r3 FAIL hint pair R=$r rc=$r0/$r1: $o1"; fail=1 ;; esac
done
for r in 0 4; do
    timeout 120 "$T/dst" 1 12 $r 0 31 400 1 0 0 5 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1 >/dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ] || [ $rc -eq 124 ]; then echo "r3 FAIL canary 31 (a hint that writes) at R=$r was not caught (rc=$rc)"; fail=1; fi
done
for r in 0 4; do
    timeout 120 "$T/dst" 1 12 $r 0 29 800 0 0 0 2 0 0 0 0 0 0 0 0 0 1 >/dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ]; then echo "r3 FAIL canary 29 (a cut proof path) at R=$r was not caught"; fail=1; fi
done
# 12-14: v2 bucket records (BKD 2): none made, counts that never change,
# each area's first record dropped
for c in 12 13 14; do
    for r in 0 4; do
        timeout 120 "$T/dst" 1 12 $r 0 $c 800 1 0 0 2 2 >/dev/null 2>&1; rc=$?
        if [ $rc -eq 0 ]; then echo "r3 FAIL canary $c at R=$r was not caught"; fail=1; fi
    done
done
for c in 1 2 3 8; do
    for r in 0 4; do
        # canary 8 (the close skips its walk of the hot leaves) needs
        # hash-ahead passes between a hot leaf's writes: FLUSH 3
        f=0
        [ $c -eq 8 ] && f=3
        timeout 120 "$T/dst" 1 12 $r $f $c 400 1 0 >/dev/null 2>&1; rc=$?
        if [ $rc -eq 0 ]; then echo "r3 FAIL canary $c at R=$r was not caught"; fail=1; fi
    done
done
# 20: a lazy child made a stub with the walk's nibble at its last depth (a
# collapse next to it then extends the wrong path; summaries only, LEAVES
# 0, so reveals make lazy children); 21: a repack of a branch's packed
# references drops the ones it should move to their new slots
for c in 20 21; do
    for r in 0 4; do
        timeout 120 "$T/dst" 1 12 $r 0 $c 400 0 0 >/dev/null 2>&1; rc=$?
        if [ $rc -eq 0 ]; then echo "r3 FAIL canary $c at R=$r was not caught"; fail=1; fi
    done
done
# churn: writes, new slots and deletes only (MASK 19), freed leaf units
# made again at once
for s in 1 2 3; do
    for r in 1 4; do
        for f in 0 3; do
            out=$(timeout 300 "$T/dst" $s 30 $r $f 0 3000 1 0 19 2>&1); rc=$?
            runs=$((runs + 1))
            case "$out" in *" bad=0 "*) [ $rc -eq 0 ] || { echo "r3 FAIL churn rc=$rc seed=$s R=$r flush=$f: $out"; fail=1; } ;; *) echo "r3 FAIL churn rc=$rc seed=$s R=$r flush=$f: $out"; fail=1 ;; esac
        done
    done
done
# the generated branch encoder against the loop; canaries 15 and 16
for s in 1 2 3; do
    out=$(timeout 120 "$T/bmj" $s 20000 0 2>&1); rc=$?
    case "$out" in *" bad=0 "*" lbad=0 bbad=0"*) [ $rc -eq 0 ] || { echo "r3 FAIL bmj rc=$rc seed=$s: $out"; fail=1; } ;; *) echo "r3 FAIL bmj rc=$rc seed=$s: $out"; fail=1 ;; esac
done
for c in 15 16 17 18 19; do
    timeout 120 "$T/bmj" 1 20000 $c >/dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ]; then echo "r3 FAIL canary $c (bmj) was not caught"; fail=1; fi
done
nfork=0
for r in 0 1 4 16; do
    for m in 0 1 2 3 4 5 6; do
        out=$(timeout 120 "$T/fork" $r $m 2>&1); rc=$?
        nfork=$((nfork + 1))
        case "$out" in *" ok=1"*) [ $rc -eq 0 ] || { echo "r3 FAIL fork R=$r mode=$m rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL fork R=$r mode=$m rc=$rc: $out"; fail=1 ;; esac
    done
done
# a hot leaf written again exactly 256 and 512 closes later, when its 8-bit
# close number has come round (store/drivers/r3_fork.tl mode 10): the root a fresh
# engine makes of the final state, inline and at 1 and 4 workers; canary 22
# (the count goes on from the close number alone) must fail
for r in 0 1 4; do
    for g in 255 256 512; do
        out=$(timeout 120 "$T/fork" $r 10 $g 2>&1); rc=$?
        nfork=$((nfork + 1))
        case "$out" in *" same=1"*) [ $rc -eq 0 ] || { echo "r3 FAIL wrap R=$r gap=$g rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL wrap R=$r gap=$g rc=$rc: $out"; fail=1 ;; esac
    done
done
timeout 120 "$T/fork" 1 10 256 22 > /dev/null 2>&1; rc=$?
if [ $rc -eq 0 ] || [ $rc -eq 124 ]; then echo "r3 FAIL canary 22 (wrap) was not caught"; fail=1; fi
# close bn's exports read across close bn + 2 (store/drivers/r3_fork.tl mode
# 11): a forked reader keeps reading block bn's storage-root and bucket
# records while bn + 1 and bn + 2 close; each read gives bn's record, finds
# them gone or halts (the area's tag changed during the read, R3_HALT + 58),
# never another block's record; canary 23 (the areas rewritten under the
# old tag) must give a bad read
for r in 1 2 4; do
    out=$(timeout 120 "$T/fork" $r 11 2>&1); rc=$?
    nfork=$((nfork + 1))
    case "$out" in *" bad=0"*) [ $rc -eq 0 ] || { echo "r3 FAIL window R=$r rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL window R=$r rc=$rc: $out"; fail=1 ;; esac
done
out=$(timeout 120 "$T/fork" 2 11 23 2>&1); rc=$?
case "$out" in *" bad=0"*) echo "r3 FAIL canary 23 (export window) was not caught: $out"; fail=1 ;; esac
# the same wrap in the DST (WRAP 1): groups of slot and account leaves hot
# in one close and written again 255, 256, 257, 511 and 512 closes later,
# random operations around them, 640 blocks, every root against the
# model's from scratch: inline and at 1, 4 and 16 workers, hashing at the
# close or every 3 writes (hash-ahead), roots read at once or one block
# behind, some with bucket records (BKD); canary 22
# (the count goes on from the close number alone) must fail, from close
# 259 (the first group written again 256 closes after its hot close)
nwrap=0
for s in 1 2; do
    for r in 0 1 4 16; do
        for f in 0 3; do
            lag=$(( (s + r + f) % 2 ))
            bkd=$(( (s + r) % 3 ))
            out=$(timeout 300 "$T/dst" $s 640 $r $f 0 30 $(( (s + r) % 3 )) $lag 0 $(( 2 + f )) $bkd 0 0 1 2>&1); rc=$?
            runs=$((runs + 1)); nwrap=$((nwrap + 1))
            case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" wgap=16"*) [ $rc -eq 0 ] || { echo "r3 FAIL wrap DST rc=$rc seed=$s R=$r flush=$f: $out"; fail=1; } ;; *) echo "r3 FAIL wrap DST rc=$rc seed=$s R=$r flush=$f lag=$lag bkd=$bkd: $out"; fail=1 ;; esac
        done
    done
done
for a in "0 0" "1 0" "4 3" "16 3"; do
    set -- $a
    out=$(timeout 300 "$T/dst" 1 640 $1 $2 22 30 1 0 0 5 0 0 0 1 2>&1); rc=$?
    case "$out" in *" first_bad=259 "*) [ $rc -eq 1 ] || { echo "r3 FAIL canary 22 (wrap DST) R=$1 flush=$2 rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL canary 22 (wrap DST) R=$1 flush=$2 was not caught at close 259 (rc=$rc): $out"; fail=1 ;; esac
done
# long runs with restarts and a hot set (RESTART, HOT): 2000 closes, r3
# stopped and started again every 97 or 250 blocks over a base frozen afresh
# from the model (the workers re-reveal what they held), 60-80% of picks
# from 8 hot accounts and 256 hot entries, every root against the model's,
# at 1, 4 and 16 workers, hashing at the close or every 64 writes, some with
# bucket records and one with WRAP's hot leaves; canary 90 (a restart keeps
# the old base, as eviction over a view pinned at the fork would) must fail
nlong=0
for a in "1 1 64 0 0 97 60" "2 4 0 2 0 250 80" "3 16 64 0 1 97 50" "4 4 64 1 0 97 70"; do
    set -- $a
    out=$(timeout 600 "$T/dst" $1 2000 $2 $3 0 40 1 0 0 5 $4 0 0 $5 $6 $7 2>&1); rc=$?
    runs=$((runs + 1)); nlong=$((nlong + 1))
    case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" restarts="*) [ $rc -eq 0 ] || { echo "r3 FAIL long DST rc=$rc ($a): $out"; fail=1; } ;; *) echo "r3 FAIL long DST rc=$rc ($a): $out"; fail=1 ;; esac
done
for r in 1 4; do
    timeout 300 "$T/dst" 1 400 $r 64 90 40 1 0 0 5 0 0 0 0 97 60 >/dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ]; then echo "r3 FAIL canary 90 (restart over the old base) at R=$r was not caught"; fail=1; fi
done
# eviction (EVICT; store/r3.tl r3_evict): every P blocks the base frozen
# afresh into one of two shared slots and r3 told to evict the storage
# tries untouched since the previous point's close, its slot as the view
# (so the view lags the newest close by P blocks), at 1, 4 and 16 workers,
# with bucket records, a hot set, churn and WRAP's hot leaves, up to 2000
# closes; canaries 91 (the workers keep their view) and 24 (eviction ignores
# the close) must fail
nev=0
for a in "1 300 1 0 0 300 1 0 0 5 0 0 0 0 0 0 5 1" "2 300 4 64 0 300 2 0 0 5 2 0 0 0 0 60 4 1" "3 300 16 0 0 300 0 0 0 2 1 0 0 0 0 0 5 2" "4 2000 4 64 0 40 1 0 0 5 0 0 0 0 0 60 7 2" "5 640 4 3 0 30 1 0 0 5 1 0 0 1 0 0 5 1" "6 1000 16 0 0 300 0 0 0 2 2 0 0 0 0 0 9 3" "7 1500 1 64 0 100 2 0 19 5 0 0 0 0 0 70 4 1"; do
    out=$(timeout 600 "$T/dst" $a 2>&1); rc=$?
    runs=$((runs + 1)); nev=$((nev + 1))
    case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" evicted="[1-9]*) [ $rc -eq 0 ] || { echo "r3 FAIL evict DST rc=$rc ($a): $out"; fail=1; } ;; *) echo "r3 FAIL evict DST rc=$rc ($a): $out"; fail=1 ;; esac
done
for c in 91 24; do
    for r in 1 4; do
        timeout 300 "$T/dst" 1 200 $r 0 $c 300 1 0 0 5 0 0 0 0 0 0 5 1 >/dev/null 2>&1; rc=$?
        if [ $rc -eq 0 ]; then echo "r3 FAIL canary $c (eviction) at R=$r was not caught"; fail=1; fi
    done
done
# regions (SPLIT 2; store/r3.tl r3_config_split, docs/engine/r3.md
# "Regions"): after every close with 16 writes a unit (an owner's slot or
# a region) is split into regions or moved whole to another worker, its
# content shipped between them, so tries live in several workers' virtual
# owners and every slot is built from their items; every root, storage
# root and bucket record still the model's, at 2 .. 16 workers, hashing at
# the close or every few writes, roots read at once or one block behind,
# summaries or leaves, bucket records, churn, a hot set, restarts and
# evictions; SPLIT 1 (only on skew) too. Canaries 25 (a move ships nothing
# below a region's node, so its receiver reads the base) and 26 (a slot
# built without each worker's last item) must fail
nspl=0
for s in 1 2 3 4; do
    for r in 2 3 4 8 16; do
        f=$(( (s + r) % 3 * 3 ))
        lag=$(( (s + r) % 2 ))
        bkd=$(( (s + r) % 4 ))
        out=$(timeout 300 "$T/dst" $s 60 $r $f 0 1500 $(( (s + r) % 3 )) $lag 0 5 $bkd 0 0 0 0 0 0 1 2 2>&1); rc=$?
        runs=$((runs + 1)); nspl=$((nspl + 1))
        case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" splits="*) [ $rc -eq 0 ] || { echo "r3 FAIL split rc=$rc seed=$s R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL split rc=$rc seed=$s R=$r flush=$f lag=$lag bkd=$bkd: $out"; fail=1 ;; esac
    done
done
for a in "5 300 4 3 0 3000 1 0 19 5 0 0 0 0 0 0 0 1 2" "6 600 8 0 0 400 2 0 0 5 1 0 0 0 0 70 0 1 2" "7 400 4 64 0 40 1 0 0 5 0 0 0 0 97 60 0 1 2" "8 300 4 64 0 300 2 0 0 5 2 0 0 0 0 60 4 1 2" "9 200 16 0 0 1500 1 0 0 5 2 0 0 0 0 80 0 1 1"; do
    out=$(timeout 600 "$T/dst" $a 2>&1); rc=$?
    runs=$((runs + 1)); nspl=$((nspl + 1))
    case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" splits="*) [ $rc -eq 0 ] || { echo "r3 FAIL split long rc=$rc ($a): $out"; fail=1; } ;; *) echo "r3 FAIL split long rc=$rc ($a): $out"; fail=1 ;; esac
done
# 92: worker 0's view advances refused under regions: the close must fail
# with R3Err.Split (exit 3, w0_hashes=15), never a wrong root
for r in 2 4; do
    out=$(timeout 300 "$T/dst" 1 300 $r 64 92 300 2 0 0 5 2 0 0 0 0 60 2 1 2 2>&1); rc=$?
    case "$out" in *" w0_hashes=15 "*) [ $rc -eq 3 ] || { echo "r3 FAIL canary 92 (views) R=$r rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL canary 92 (views) R=$r not R3Err.Split (rc=$rc): $out"; fail=1 ;; esac
done
for c in 25 26; do
    for r in 2 4; do
        timeout 300 "$T/dst" 1 60 $r 0 $c 1500 1 0 0 5 0 0 0 0 0 0 0 1 2 >/dev/null 2>&1; rc=$?
        if [ $rc -eq 0 ]; then echo "r3 FAIL canary $c (regions) at R=$r was not caught"; fail=1; fi
    done
done
# eviction inside tries (EVDEPTH; store/r3.tl r3_evict_sub): cold clean
# subtrees at nibble depth 2..5 made stubs and revealed again from the
# lagging view, at 1, 4 and 16 workers, with bucket records, a hot set,
# churn and WRAP; canary 30 (the subtree's last write ignored) must fail
for a in "1 300 1 0 0 300 1 0 0 5 0 0 0 0 0 0 5 1 0 0 0 0 2" "2 300 4 64 0 300 2 0 0 5 2 0 0 0 0 60 4 1 0 0 0 0 3" "3 300 16 0 0 300 0 0 0 2 1 0 0 0 0 0 5 2 0 0 0 0 2" "4 2000 4 64 0 40 1 0 0 5 0 0 0 0 0 60 7 2 0 0 0 0 3" "5 640 4 3 0 30 1 0 0 5 1 0 0 1 0 0 5 1 0 0 0 0 2" "6 1000 16 0 0 300 0 0 0 2 2 0 0 0 0 0 9 3 0 0 0 0 5" "7 1500 1 64 0 100 2 0 19 5 0 0 0 0 0 70 4 1 0 0 0 0 2" "8 400 4 0 0 1500 1 0 0 5 2 0 0 0 0 0 3 1 0 0 0 0 4"; do
    out=$(timeout 600 "$T/dst" $a 2>&1); rc=$?
    runs=$((runs + 1)); nev=$((nev + 1))
    case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" subs="[1-9]*) [ $rc -eq 0 ] || { echo "r3 FAIL in-trie evict DST rc=$rc ($a): $out"; fail=1; } ;; *) echo "r3 FAIL in-trie evict DST rc=$rc ($a): $out"; fail=1 ;; esac
done
for r in 1 4; do
    timeout 300 "$T/dst" 1 300 $r 0 30 300 1 0 0 5 0 0 0 0 0 0 5 1 0 0 0 0 2 >/dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ]; then echo "r3 FAIL canary 30 (in-trie eviction) at R=$r was not caught"; fail=1; fi
done
# the same with a target (EVTARGET: each worker stops at that many live
# units, the oldest cold subtrees first), low enough that some evictions
# stop part way: every root and bucket record still the model's
for a in "1 300 1 0 0 300 1 0 0 5 0 0 0 0 0 0 5 1 0 0 0 0 2 30000" "2 300 4 64 0 300 2 0 0 5 2 0 0 0 0 60 4 1 0 0 0 0 3 1000" "3 300 16 0 0 300 0 0 0 2 1 0 0 0 0 0 5 2 0 0 0 0 2 1000" "7 1500 1 64 0 100 2 0 19 5 0 0 0 0 0 70 4 1 0 0 0 0 2 30000"; do
    out=$(timeout 600 "$T/dst" $a 2>&1); rc=$?
    runs=$((runs + 1)); nev=$((nev + 1))
    case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" subs="[1-9]*) [ $rc -eq 0 ] || { echo "r3 FAIL in-trie evict target DST rc=$rc ($a): $out"; fail=1; } ;; *) echo "r3 FAIL in-trie evict target DST rc=$rc ($a): $out"; fail=1 ;; esac
done
for r in 1 4; do
    timeout 300 "$T/dst" 1 300 $r 0 30 300 1 0 0 5 0 0 0 0 0 0 5 1 0 0 0 0 2 1000 >/dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ]; then echo "r3 FAIL canary 30 (in-trie eviction, target) at R=$r was not caught"; fail=1; fi
done
# the external owner (XO 1, argument 26; store/r3.tl r3_config_xown mode
# Ext, store/r3x_model.tl the seam): account 0's storage written through
# the model seam, never held by the workers, deleted and re-created in odd
# seeds; every root and storage root the model's, inline and at 1, 4 and 16
# workers, and with reveal-only hints (HINT 1 and 2: hints into the
# owner's storage are dropped, never asked of the provider); canary 93
# (the seam posts each root a bit off) must fail
nxo=0
for s in 1 2 3 4 5 6; do
    for r in 0 1 4 16; do
        f=$(( (s + r) % 3 * 3 ))
        lag=$(( (s + r / 4) % 2 ))
        bkd=$(( (s + r) % 4 ))
        out=$(timeout 300 "$T/dst" $s 30 $r $f 0 1500 $(( (s + r) % 3 )) $lag 0 5 $bkd 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1 2>&1); rc=$?
        runs=$((runs + 1)); nxo=$((nxo + 1))
        case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" xo=1 xw="[1-9]*) [ $rc -eq 0 ] || { echo "r3 FAIL xo rc=$rc seed=$s R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL xo rc=$rc seed=$s R=$r flush=$f lag=$lag bkd=$bkd: $out"; fail=1 ;; esac
    done
done
for a in "3 60 4 0 0 1500 1 0 0 5 1 0 0 0 0 0 0 0 2 0 0 0 0 0 0 1" "7 300 4 64 0 40 1 0 0 5 0 0 0 0 97 60 0 0 0 0 0 0 0 0 0 1" "1 300 4 0 0 300 1 0 0 5 0 0 0 0 0 0 5 1 0 0 0 0 0 0 0 1" "5 200 16 3 0 3000 1 0 19 5 2 0 0 0 0 70 0 0 0 0 0 0 0 0 0 1" "1 30 4 0 0 1500 1 0 0 5 1 0 0 0 0 0 0 0 0 0 0 0 0 0 1 1" "2 30 16 0 0 1500 1 0 0 5 1 0 0 0 0 0 0 0 0 0 0 0 0 0 2 1"; do
    out=$(timeout 600 "$T/dst" $a 2>&1); rc=$?
    runs=$((runs + 1)); nxo=$((nxo + 1))
    case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*" xo=1 xw="[1-9]*) [ $rc -eq 0 ] || { echo "r3 FAIL xo long rc=$rc ($a): $out"; fail=1; } ;; *) echo "r3 FAIL xo long rc=$rc ($a): $out"; fail=1 ;; esac
done
for r in 0 1 4 16; do
    timeout 120 "$T/dst" 1 12 $r 0 93 800 1 0 0 5 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1 >/dev/null 2>&1; rc=$?
    if [ $rc -ne 1 ]; then echo "r3 FAIL canary 93 (the external owner's roots a bit off) at R=$r was not caught (rc=$rc)"; fail=1; fi
done
# workers forked by another process (mode 8), and its canary (mode 9: the
# workers' r3 map read-only, so they die; the parent must fail, not hang)
for r in 1 4 16; do
    out=$(timeout 120 "$T/fork" $r 8 2>&1); rc=$?
    nfork=$((nfork + 1))
    case "$out" in *" ok=1"*) [ $rc -eq 0 ] || { echo "r3 FAIL refork R=$r rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL refork R=$r rc=$rc: $out"; fail=1 ;; esac
    timeout 120 "$T/fork" $r 9 >/dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ] || [ $rc -eq 124 ]; then echo "r3 FAIL canary refork-ro R=$r (rc=$rc) was not caught"; fail=1; fi
done
# waking (store/drivers/r3_fork.tl modes 12 and 13; docs/engine/r3.md
# "Waiting and waking"), with a 1 s futex backstop: a worker asleep on its
# empty ring is woken by the next publish (each of 16 single records
# applied in under 250 ms, no sleep ended by the backstop with records
# waiting) at 1, 2 and 4 workers, and the producer asleep on a full ring is
# woken by the worker that frees it; canaries 27 (a publish never wakes)
# and 28 (a worker never wakes the producer) must fail
for a in "1 12" "2 12" "4 12" "1 13"; do
    out=$(timeout 120 "$T/fork" $a 2>&1); rc=$?
    nfork=$((nfork + 1))
    case "$out" in *" late=0 ok=1"*) [ $rc -eq 0 ] || { echo "r3 FAIL wake $a rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL wake $a rc=$rc: $out"; fail=1 ;; esac
done
for a in "2 12 27" "1 13 28"; do
    timeout 120 "$T/fork" $a > /dev/null 2>&1; rc=$?
    if [ $rc -eq 0 ] || [ $rc -eq 124 ]; then echo "r3 FAIL canary wake $a (rc=$rc) was not caught"; fail=1; fi
done
# madvise over r3's pool (store/drivers/r3_fork.tl mode 14): r3_pw need
# not start on a page, so r3s_madv advises the span's whole pages; the
# pool's MADV_HUGEPAGE returns 0 (-22 without transparent huge pages in the
# kernel) and populate-ahead returns 0 and faults the pages in (no faults
# reading them after; with THP they may fault in as 2 MiB pages)
thp=0
[ -d /sys/kernel/mm/transparent_hugepage ] && thp=1
out=$(timeout 120 "$T/fork" 0 14 $thp 2>&1); rc=$?
nfork=$((nfork + 1))
case "$out" in *" ok=1"*) [ $rc -eq 0 ] || { echo "r3 FAIL madv rc=$rc: $out"; fail=1; } ;; *) echo "r3 FAIL madv rc=$rc: $out"; fail=1 ;; esac
# the late pass (store/r3.tl r3_config_tail): a hash-ahead pass TAIL
# records before each block's predicted end, or (TAIL 1) the adaptive passes
# timed from the last block (blocks here vary in size, so they land anywhere,
# or not at all), alone and with the hot leaves listed so far
# marked and hashed in it (TAILHOT 1, with a hot set so leaves are hot),
# inline and at 1..16 workers, flush passes on and off, lagged roots
ntail=0
for s in 1 2 3 4; do
    for r in 0 1 4 8 16; do
        f=$(( (s + r) % 3 * 5 ))
        lag=$(( (s + r) % 2 ))
        for th in "16 0" "200 1" "600 1" "1 0" "1 1"; do
            set -- $th
            out=$(timeout 300 "$T/dst" $s "$BLOCKS" $r $f 0 1500 $(( (s + r) % 3 )) $lag 0 $(( (s + r) % 3 * 2 + 1 )) $(( (s + r) % 4 )) 0 0 0 0 70 0 1 0 0 $1 $2 2>&1); rc=$?
            runs=$((runs + 1)); ntail=$((ntail + 1))
            case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*) [ $rc -eq 0 ] || { echo "r3 FAIL tail rc=$rc seed=$s R=$r tail=$th: $out"; fail=1; } ;; *) echo "r3 FAIL tail rc=$rc seed=$s R=$r flush=$f tail=$th: $out"; fail=1 ;; esac
        done
    done
done
# and over the wrap's hot leaves (written again 255..512 closes later)
for r in 0 4; do
    out=$(timeout 300 "$T/dst" 2 640 $r 5 0 30 1 0 0 3 0 0 0 1 0 0 0 1 0 0 8 1 2>&1); rc=$?
    runs=$((runs + 1)); ntail=$((ntail + 1))
    case "$out" in *" bad=0 "*) [ $rc -eq 0 ] || { echo "r3 FAIL tail wrap rc=$rc R=$r: $out"; fail=1; } ;; *) echo "r3 FAIL tail wrap rc=$rc R=$r: $out"; fail=1 ;; esac
done
# passes asked mid-block (store/r3.tl r3_pass, disk3's TL_XE_P2H): a PASS
# record every P operations, hot leaves hashed in it (a hot set, so they are
# written again after), inline and at 1..16 workers, flush passes on and
# off, lagged roots, alone and with the adaptive late passes
npass=0
for s in 1 2 3; do
    for r in 0 1 4 16; do
        f=$(( (s + r) % 3 * 5 ))
        lag=$(( (s + r) % 2 ))
        for pt in "7 0" "64 0" "200 1"; do
            set -- $pt
            out=$(timeout 300 "$T/dst" $s "$BLOCKS" $r $f 0 1500 $(( (s + r) % 3 )) $lag 0 $(( (s + r) % 3 * 2 + 1 )) $(( (s + r) % 4 )) 0 0 0 0 70 0 1 0 0 $2 $2 0 0 0 0 $1 2>&1); rc=$?
            runs=$((runs + 1)); npass=$((npass + 1))
            case "$out" in *" bad=0 "*" bkbad=0 bkmiss=0"*) [ $rc -eq 0 ] || { echo "r3 FAIL pass rc=$rc seed=$s R=$r pass=$pt: $out"; fail=1; } ;; *) echo "r3 FAIL pass rc=$rc seed=$s R=$r flush=$f pass=$pt: $out"; fail=1 ;; esac
        done
    done
done
while read -r name root; do
    [ -f tests/store/vectors/$name.json ] || continue
    "$T/gv" - < tests/store/vectors/$name.json > "$T/$name.lines" || { echo "r3 FAIL genesis $name: convert"; fail=1; continue; }
    for r in 0 4; do
        out=$("$T/lines" "$root" $r < "$T/$name.lines"); rc=$?
        [ $rc -eq 0 ] || { echo "r3 FAIL genesis $name R=$r: $out (want $root)"; fail=1; }
    done
done < tests/store/vectors/state_roots.txt
[ $fail -eq 0 ] && echo "r3_dst: ok ($runs DST runs ($nwrap of 640 blocks with leaves written again 255..512 closes after a hot close, $nlong of 2000 blocks with restarts and a hot set, $nev with evictions, 8 of them inside tries, $nspl with regions split and moved, $npf with every proof against mpt_mem, $ntail with the late pass, $npass with passes asked mid-block, $nhint with reveal-only hints, $nxo with an external owner), 36 canaries caught (22: the close number wraps, in r3_fork and the DST; 23: a close's exports rewritten under the old tag; 27 and 28: a lost wake; 29: a cut proof path; 31: a hint that writes; 93: the external owner's roots a bit off), branch, leaf and batch encoders vs their loops, genesis roots, $nfork forked-child runs)" || echo "r3_dst: FAILED"
exit $fail

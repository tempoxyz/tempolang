#!/bin/sh
# Datadir v2 (src-tl/store/v2.tl, docs/DISK_NODE.md M1 and M2) against a
# model over simdisk: store/drivers/v2_dst.tl's modes (d: random blocks,
# every staged root against store/mpt_mem.tl's root of the model built from
# scratch, reads after commits; c: power loss at a random disk op of a third
# of the commits, the state after open is the last acknowledged block or the
# one in flight; x: bit rot and misdirected writes too, detected or exact)
# and the same three over M2's path (D, C, X: blocks finalized through the
# logical WAL into delta layers, merged into pages every 1-7 blocks, reopened
# by WAL recovery or after a clean close) over SEEDS seeds, each at the
# default bucket (512 leaves), 4 and 2 (deep tries, promotion and splits),
# with and without slot preimages. Then the power loss at every disk op of a
# finalize (C with a fixed op offset 1..64: appends, syncs, merges, the
# superblock flip). Then the canaries (store/v2.tl v2_canary 1-4: no fsync
# before the superblock, a staged delete ignored by the bucket merge, a
# lifted branch without its path nibble, a wipe that keeps the owner's
# pages; store/v2_wal.tl v2w_canary 1-4 as 11-14: an acknowledgment before
# the WAL's fdatasync, a replay that drops wipes, a merge that leaves the
# WAL's low water behind, a merge without the pages' fsync): each must fail
# at some seed of up to 40 (bucket 2, 120 blocks; most catch within a few).
# Modes U and V are kept roots (one root per block, DISK_NODE.md 4.1): each
# block rooted over the kept layers of the blocks before it and kept,
# aborted or popped; the bottom kept layer finalized without a root or
# from staging; V with power loss in the finalizations. Canaries 17 and 18
# (v2w_canary 7, 8: finalizing a kept layer keeps the segments above it
# too; a batch with a wipe kept) run in mode U, canary 22 (the delta
# layers' union forgets wipes) in mode D; every read check in the WAL modes
# also compares the union's answers with a search of every layer. Canary
# 20 (v2w_canary 10: the syncer's answer taken without the sync, so a block
# is acknowledged before its record is durable) runs in mode C. Mode u is
# U with every keep's root changes exported, undone and imported again
# (store/v2_wal.tl v2_seg_export, v2_keep_import: a root made by another
# process); canary 40 (the import drops the accounts' rooted fields) runs
# in it. Modes G, H and I are D, D and C with every block finalized with
# the model's root and no v2 root (store/v2_wal.tl v2_finalize_given, the
# r3 path's finalization): the summaries stay the superblock's until a
# merge, whose own root must be the given one; G and I pass the model's
# storage roots and export, undo and import each merge's summaries (the
# forked merger's path to the node), H leaves storage roots unknown; each
# also runs merging every block and every 32. Canaries 41 (the import
# skipped), 42 (a sixth of the given roots wrong: the merge or recovery
# must catch them, the driver's own root check off), 44 (a quarter of the
# storage roots passed wrong), 45 (the merges make and deepen no trie:
# after every finalization each live trie must be at its count's depth)
# and 52 (given mode turned on before the steps of v2_finalize_given that
# can fail: G and I try each open's first given finalization with a wrong
# exists first, which must fail and leave given mode off) run in mode G. Every given mode also hands v2, before each finalization,
# the model's record of every bucket the block touched (r3's per-bucket
# summaries: store/v2_merge.tl v2g_buckets, store/v2_root.tl's v2f_
# section), an aborted block's records too and a decoy at another depth
# per owner: the runs above self-check (every merge rebuilds each bucket
# it has a record for and compares, store/v2_merge.tl v2g_selfcheck), and
# the fast-path runs below install the records unchecked
# (TL_V2_RECHECK=9999, argument 16), over the batched roots and v2.tl's
# serial ones, and must still meet every merge's given root and every
# root and read check. Canaries 48 (the records' NODE hashes wrong: the
# merge's root check, exit 116), 49 (their counts wrong: the self-check,
# exit 119), 50 (records count before their block is final and past the
# merge's newest block: exit 116) and 51 (a record of another depth kept
# and installed: exit 116) run in mode G.
# Mode w is U with every block kept before its root and given it after
# (v2_keep_defer, v2_keep_attach). Modes p and P (P: V's power loss) are the
# pipelined node's store (node/state_disk2_pipe.tl): blocks kept before
# their roots, the next block staged over the waiting layer, its root made
# as the sealer makes it (v2_root_waiting: the layer veiled, its batch
# restaged from it) before or after the finalizations and merges that
# follow, some exports refused, and attached; every root against mpt_mem,
# reads and storage roots through the waiting layer; canary 60 (the waiting
# layer rooted with it in view) and 61 (attach rewrites the account entries
# a forked reader may read, in place) run in p.
# Page join (TL_V2_JOIN=1, store/v2.tl v2_rewrite: a page under half full
# takes in the owner's next page): every mode again with it on, index
# chunks split past 8 entries (argument 18) so joins meet chunk edges, and
# G with the bucket records installed unchecked (argument 16); pages must
# be absorbed, some across a chunk edge. Canaries 5 (the join drops the
# absorbed page's last record) and 6 (the absorbed page freed at once,
# not after the flip: a power loss reads the page it was reused for) run
# with it in modes c and C.
# Usage: sh tests/store/v2_dst.sh [SEEDS] [BLOCKS]
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
SEEDS=${1:-4}
BLOCKS=${2:-60}
T=${TMPDIR:-/tmp}/tl-store-v2.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
"$TLC" build0 src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/ndb_ck_none.tl $S/v2_nrun.tl $S/v2_sim.tl $S/v2_wal_sim.tl $S/v2_sim_batch.tl $S/drivers/v2_dst.tl -o "$T/v2_dst" >/dev/null || { echo "v2_dst build FAILED"; exit 1; }
run() { i=0; while :; do "$@" && return 0; rc=$?; { [ $rc -ne 126 ] || [ $i -ge 5 ]; } && return $rc; i=$((i+1)); sleep 0.2; done; }
# ONE="MODE SEED BLOCKS BUCKET PRE": that run alone (tests/bugrev's cases)
if [ -n "${ONE:-}" ]; then
    # shellcheck disable=SC2086
    last=$(run "$T/v2_dst" $ONE 2>&1 | tail -n 1)
    echo "v2_dst $ONE: $last"
    case "$last" in *" fail=0") exit 0 ;; *) exit 1 ;; esac
fi
fail=0
runs=0
for m in d c x D C X U V u G H I w p P; do
    s=1
    while [ $s -le $SEEDS ]; do
        for b in 0 4 2; do
            for p in 0 1; do
                out=$(run "$T/v2_dst" $m $s $BLOCKS $b $p 2>&1); rc=$?
                last=$(echo "$out" | tail -n 1)
                runs=$((runs + 1))
                case "$last" in
                    *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL $m seed $s bucket $b pre $p rc=$rc: $last"; fail=1; } ;;
                    *) echo "v2_dst FAIL $m seed $s bucket $b pre $p rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
                esac
            done
        done
        [ $b = 2 ] && [ $p = 1 ] && echo "$last"
        s=$((s + 1))
    done
done
echo "v2_dst runs=$runs"
# given roots merged every block (each given root checked by a merge) and
# every 32 blocks
gk=0
for m in G H I; do
    for k in 1 32; do
        s=1
        while [ $s -le $SEEDS ]; do
            for b in 0 2; do
                out=$(run "$T/v2_dst" $m $s $BLOCKS $b $((s % 2)) 0 1 0 0 0 0 0 $k 2>&1); rc=$?
                last=$(echo "$out" | tail -n 1)
                gk=$((gk + 1))
                case "$last" in
                    *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL $m seed $s bucket $b merge every $k rc=$rc: $last"; fail=1; } ;;
                    *) echo "v2_dst FAIL $m seed $s bucket $b merge every $k rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
                esac
            done
            s=$((s + 1))
        done
    done
done
echo "v2_dst given-root merge-cadence runs=$gk"
# bucket records: self-checked over v2.tl's serial roots, then the fast
# path (records installed unchecked) over both root paths; installs and
# checks must both happen
fr=0
fin=0
fch=0
for m in G H I; do
    for ref in 0 1; do
        for fast in 0 1; do
            [ $fast = 0 ] && [ $ref = 0 ] && continue
            s=1
            while [ $s -le $SEEDS ]; do
                for b in 2 4; do
                    out=$(run env TL_V2_RECHECK=9999 "$T/v2_dst" $m $s $BLOCKS $b $((s % 2)) 0 1 0 $ref 0 0 0 0 0 0 $fast 2>&1); rc=$?
                    last=$(echo "$out" | tail -n 1)
                    fr=$((fr + 1))
                    fin=$((fin + $(echo "$out" | sed -n 's/^v2_dst flat installs=\([0-9]*\).*/\1/p' | tail -n 1)))
                    fch=$((fch + $(echo "$out" | sed -n 's/^v2_dst flat .* checks=\([0-9]*\).*/\1/p' | tail -n 1)))
                    case "$last" in
                        *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL records $m seed $s bucket $b serial $ref fast $fast rc=$rc: $last"; fail=1; } ;;
                        *) echo "v2_dst FAIL records $m seed $s bucket $b serial $ref fast $fast rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
                    esac
                done
                s=$((s + 1))
            done
        done
    done
done
echo "v2_dst bucket-record runs=$fr installed=$fin checked=$fch"
[ "$fin" -gt 0 ] && [ "$fch" -gt 0 ] || { echo "v2_dst FAIL bucket records: none installed or none checked"; fail=1; }
# A rotating block of seeds past the fixed ones, different for every commit
# (from HEAD's hash; TL_V2DST_BASE=n repeats a run), so a bug only some
# seed reaches cannot sit unseen behind seeds 1..SEEDS (the seed-6 union
# bug below sat for a day): 8 more for the kept-root modes (U, V, u),
# cheap, and 2 more for the WAL modes (D, C, X), at bucket 2 and 0.
base=${TL_V2DST_BASE:-$(( ( $(printf '%d' 0x$(git rev-parse --short=7 HEAD 2>/dev/null || date +%j)) % 900000 ) + 100 ))}
echo "v2_dst rotating seeds from $base"
rot=0
for m in U V u w p P D C X G H I; do
    k=8
    case $m in D|C|X|G|H|I) k=2 ;; esac
    i=0
    while [ $i -lt $k ]; do
        s=$((base + i))
        for b in 2 0; do
            p=$(( (s + b) % 2 ))
            out=$(run "$T/v2_dst" $m $s $BLOCKS $b $p 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            rot=$((rot + 1))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL $m seed $s bucket $b pre $p rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_dst FAIL $m seed $s bucket $b pre $p rc=$rc: $last (TL_V2DST_BASE=$base)"; echo "$out" | head -3; fail=1 ;;
            esac
        done
        i=$((i + 1))
    done
done
echo "v2_dst rotating runs=$rot"
# Seeds a rotating block once failed on, kept: X 803791 (a misdirected
# write over the only superblock naming the WAL; the other, from before
# the WAL, opened a fresh one over acknowledged records)
for one in "X 803791 60 0 1"; do
    # shellcheck disable=SC2086
    out=$(run "$T/v2_dst" $one 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    case "$last" in
        *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL kept $one rc=$rc: $last"; fail=1; } ;;
        *) echo "v2_dst FAIL kept $one rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
    esac
done
# page join on (TL_V2_JOIN=1), chunks of 8 index entries (argument 18)
jr=0
jn=0
jx=0
for m in d c x D C X U V u G H I w p P; do
    s=1
    while [ $s -le $SEEDS ]; do
        for p in 0 1; do
            out=$(run env TL_V2_JOIN=1 "$T/v2_dst" $m $s $BLOCKS 2 $p 0 1 0 0 0 0 0 0 0 0 0 0 8 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            jr=$((jr + 1))
            v=$(echo "$out" | sed -n 's/^v2_dst join joins=\([0-9]*\).*/\1/p' | tail -n 1)
            jn=$((jn + ${v:-0}))
            v=$(echo "$out" | sed -n 's/^v2_dst join .* edge=\([0-9]*\).*/\1/p' | tail -n 1)
            jx=$((jx + ${v:-0}))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL join $m seed $s pre $p rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_dst FAIL join $m seed $s pre $p rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
        done
        s=$((s + 1))
    done
done
for m in G H I; do
    s=1
    while [ $s -le $SEEDS ]; do
        out=$(run env TL_V2_JOIN=1 TL_V2_RECHECK=9999 "$T/v2_dst" $m $s $BLOCKS 2 $((s % 2)) 0 1 0 0 0 0 0 0 0 0 1 0 8 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        jr=$((jr + 1))
        v=$(echo "$out" | sed -n 's/^v2_dst join joins=\([0-9]*\).*/\1/p' | tail -n 1)
        jn=$((jn + ${v:-0}))
        case "$last" in
            *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL join records $m seed $s rc=$rc: $last"; fail=1; } ;;
            *) echo "v2_dst FAIL join records $m seed $s rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
        esac
        s=$((s + 1))
    done
done
echo "v2_dst join runs=$jr joins=$jn edge=$jx"
[ "$jn" -gt 0 ] && [ "$jx" -gt 0 ] || { echo "v2_dst FAIL join: no page absorbed or none across a chunk edge"; fail=1; }
for c in 5 6; do
    m=c
    [ $c = 6 ] && m=C
    s=1; caught=0
    while [ $s -le 40 ] && [ $caught = 0 ]; do
        last=$(run env TL_V2_JOIN=1 "$T/v2_dst" $m $s 120 2 0 $c 1 0 0 0 0 0 0 0 0 0 0 8 2>&1 | tail -n 1)
        case "$last" in *" fail=0") ;; *) caught=$s ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_dst canary $c NOT caught in 40 seeds"; fail=1; else echo "v2_dst canary $c caught (seed $caught)"; fi
done
# regressions (mode X; its documented residual, the last acknowledged record
# damaged past the mend with no trace of the next, is counted apart as
# detected=N/R and is not a failure: docs/DISK_NODE.md 5): an acknowledged
# WAL record damaged in both copies
# after a power loss (bit rot, a misdirected write) was taken for the torn
# end of the log and its block silently dropped (store/v2_wal.tl
# v2w_read_mend, v2w_followed): 14883 and 15368 are mended from the two
# copies, 15066 is reported; 15012 and 15102 failed before the WAL syncer
for s in 14883 15012 15066 15102 15368; do
    for p in 0 1; do
        last=$(run "$T/v2_dst" X $s 60 2 $p 2>&1 | tail -n 1)
        case "$last" in *" fail=0") ;; *) echo "v2_dst FAIL X seed $s bucket 2 pre $p (WAL record damaged in both copies): $last"; fail=1 ;; esac
    done
done
# regression (37f83d09): after kept-layer pops the account leaves of a root
# read a stale union (store/v2_delta.tl v2l_leaves); seed 6 hits it
for b in 0 2; do
    last=$(run "$T/v2_dst" U 6 60 $b 0 2>&1 | tail -n 1)
    case "$last" in *" fail=0") ;; *) echo "v2_dst FAIL U seed 6 bucket $b (union after pops): $last"; fail=1 ;; esac
done
# a power loss at every disk op of a finalize (with merges every 1-3 blocks)
o=1
swept=0
while [ $o -le 64 ]; do
    for s in 1 2; do
        out=$(run "$T/v2_dst" C $s 40 2 $((o % 2)) 0 1 0 0 0 0 0 $((1 + (o + s) % 3)) $o 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        swept=$((swept + 1))
        case "$last" in
            *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL op $o seed $s rc=$rc: $last"; fail=1; } ;;
            *) echo "v2_dst FAIL op $o seed $s rc=$rc: $last"; fail=1 ;;
        esac
    done
    o=$((o + 1))
done
echo "v2_dst every-op runs=$swept"
# The owner run (store/v2.tl v2nr_, TL_V2_NRUN): the driver's run owner is
# the owner with the most slots in the committed model at each create and
# open. Every mode again with the run packed (TL_V2_NRUN=1), seeds
# 1..SEEDS at buckets 0 and 2, every page written decoded back
# (TL_V2_NRUN_CHECK=1). Then the given modes merging every block and every
# 32, and the power loss at every disk op of a finalize, with the run
# packed.
nr=0
for n in 1; do
    for m in d c x D C X U V u G H I w p P; do
        s=1
        while [ $s -le $SEEDS ]; do
            for b in 0 2; do
                out=$(run env TL_V2_NRUN=$n TL_V2_NRUN_CHECK=1 "$T/v2_dst" $m $s $BLOCKS $b $((s % 2)) 2>&1); rc=$?
                last=$(echo "$out" | tail -n 1)
                nr=$((nr + 1))
                case "$last" in
                    *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL nrun $n $m seed $s bucket $b rc=$rc: $last"; fail=1; } ;;
                    *) echo "v2_dst FAIL nrun $n $m seed $s bucket $b rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
                esac
            done
            s=$((s + 1))
        done
    done
done
for m in G H I; do
    for k in 1 32; do
        s=1
        while [ $s -le $SEEDS ]; do
            out=$(run env TL_V2_NRUN=1 TL_V2_NRUN_CHECK=1 "$T/v2_dst" $m $s $BLOCKS 2 $((s % 2)) 0 1 0 0 0 0 0 $k 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            nr=$((nr + 1))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL nrun 1 $m seed $s merge every $k rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_dst FAIL nrun 1 $m seed $s merge every $k rc=$rc: $last"; fail=1 ;;
            esac
            s=$((s + 1))
        done
    done
done
o=1
while [ $o -le 64 ]; do
    out=$(run env TL_V2_NRUN=1 TL_V2_NRUN_CHECK=1 "$T/v2_dst" C 1 40 2 $((o % 2)) 0 1 0 0 0 0 0 $((1 + (o + 1) % 3)) $o 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    nr=$((nr + 1))
    case "$last" in
        *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL nrun 1 op $o rc=$rc: $last"; fail=1; } ;;
        *) echo "v2_dst FAIL nrun 1 op $o rc=$rc: $last"; fail=1 ;;
    esac
    o=$((o + 1))
done
echo "v2_dst nrun runs=$nr"
# Shared 8-byte key prefixes (the driver's TL_V2_DST_K8=G: every G slots'
# hashes share their first 8 bytes, which real keccaks never do, so a page
# boundary can fall inside a k8 group): only the encoders' strict fences
# (store/v2.tl v2_encode and the owner run's v2nr_put) keep a group on one
# page, or a later read of a key of the group misses. Every mode at seeds
# 1..SEEDS (groups of 8, 16 and 3; buckets 2 and 0; with and without
# preimages), with the run off and packed (TL_V2_NRUN 0 and 1,
# TL_V2_NRUN_CHECK=1). tests/bugrev's v2_fence_cut and v2nr_fence_cut drop
# each encoder's fence.
k8=0
for n in 0 1; do
    for m in d c x D C X U V u G H I w p P; do
        s=1
        while [ $s -le $SEEDS ]; do
            g=8
            case $((s % 3)) in 2) g=16 ;; 0) g=3 ;; esac
            b=$((2 * (s % 2)))
            p=$(((s / 2) % 2))
            out=$(run env TL_V2_DST_K8=$g TL_V2_NRUN=$n TL_V2_NRUN_CHECK=1 "$T/v2_dst" $m $s $BLOCKS $b $p 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            k8=$((k8 + 1))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL k8 $g nrun $n $m seed $s bucket $b pre $p rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_dst FAIL k8 $g nrun $n $m seed $s bucket $b pre $p rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
            s=$((s + 1))
        done
    done
done
echo "v2_dst shared-k8 runs=$k8"
# the owner run's canary (TL_V2NR_CAN=4, mode G): one old position's
# Replace dropped (the index's checks or the state comparison)
for c in 4; do
    s=1; caught=0; code=0
    while [ $s -le 40 ] && [ $caught = 0 ]; do
        out=$(run env TL_V2_NRUN=1 TL_V2NR_CAN=$c "$T/v2_dst" G $s 120 2 0 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        case "$last" in *" fail=0") [ $rc -eq 0 ] || { caught=$s; code=$rc; } ;; *) caught=$s; code=$rc ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_dst nrun canary $c NOT caught in 40 seeds"; fail=1
    else echo "v2_dst nrun canary $c caught (seed $caught, exit $code)"; fi
done
# The external storage-root owner (store/v2.tl v2_config_xown, TL_D3_NDB;
# the driver's TL_V2_DST_XOWN=1: account 5's slots never reach v2, the
# model roots them and gives v2 that storage root, v2_xown_stage, in every
# block that changed them): every mode but the pipelined and sealer ones
# (u, p, P restage layers, store/v2_wal.tl v2_stage_layer, refused for it)
# at seeds 1..SEEDS, buckets 0 and 2; the given modes and D merging every
# block and every 32, also with every merge re-rooted whole
# (TL_V2_RECHECK=1); the given modes with the bucket records installed
# unchecked; the power loss at every disk op of a finalize. Roots must be
# given (given= > 0). Then the canary (TL_V2X_CAN=1: a merge roots the
# owner from its pages' record) must be caught in modes D and G.
xo=0
xg=0
xone() { # the run's name, then the driver's environment and arguments
    name=$1; shift
    out=$(run env TL_V2_DST_XOWN=1 "$@" 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    xo=$((xo + 1))
    g=$(echo "$out" | sed -n 's/^v2_dst xown staged=[0-9]* given=\([0-9]*\).*/\1/p' | tail -n 1)
    xg=$((xg + ${g:-0}))
    case "$last" in
        *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL xown $name rc=$rc: $last"; fail=1; } ;;
        *) echo "v2_dst FAIL xown $name rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
    esac
}
for m in d c x D C X U V w G H I; do
    s=1
    while [ $s -le $SEEDS ]; do
        for b in 0 2; do
            xone "$m seed $s bucket $b" "$T/v2_dst" $m $s $BLOCKS $b $((s % 2))
        done
        s=$((s + 1))
    done
done
for m in G H I D; do
    for k in 1 32; do
        s=1
        while [ $s -le $SEEDS ]; do
            xone "$m seed $s merge every $k" "$T/v2_dst" $m $s $BLOCKS 2 $((s % 2)) 0 1 0 0 0 0 0 $k
            xone "$m seed $s merge every $k recheck" TL_V2_RECHECK=1 "$T/v2_dst" $m $s $BLOCKS 2 $((s % 2)) 0 1 0 0 0 0 0 $k
            s=$((s + 1))
        done
    done
done
for m in G H I; do
    s=1
    while [ $s -le $SEEDS ]; do
        xone "records $m seed $s" TL_V2_RECHECK=9999 "$T/v2_dst" $m $s $BLOCKS 4 $((s % 2)) 0 1 0 0 0 0 0 0 0 0 1
        s=$((s + 1))
    done
done
o=1
while [ $o -le 64 ]; do
    xone "op $o" "$T/v2_dst" C 1 40 2 $((o % 2)) 0 1 0 0 0 0 0 $((1 + (o + 1) % 3)) $o
    o=$((o + 1))
done
# a datadir's first NDB open (TL_V2_DST_XOWN=2: the owner armed but
# ordinary until block BLOCKS / 2, then made external after a clean close
# and open with a checkpoint written at once; at the end an open without
# it armed refused, 21, and the checkpoint read back)
for m in D G H I C; do
    s=1
    while [ $s -le $SEEDS ]; do
        for b in 0 2; do
            out=$(run env TL_V2_DST_XOWN=2 "$T/v2_dst" $m $s $BLOCKS $b $((s % 2)) 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            xo=$((xo + 1))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_dst FAIL xown first open $m seed $s bucket $b rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_dst FAIL xown first open $m seed $s bucket $b rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
        done
        s=$((s + 1))
    done
done
echo "v2_dst xown runs=$xo given=$xg"
[ "$xg" -gt 0 ] || { echo "v2_dst FAIL xown: no storage root given"; fail=1; }
for m in D G; do
    s=1; caught=0; code=0
    while [ $s -le 40 ] && [ $caught = 0 ]; do
        out=$(run env TL_V2_DST_XOWN=1 TL_V2X_CAN=1 "$T/v2_dst" $m $s 120 2 0 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        case "$last" in *" fail=0") [ $rc -eq 0 ] || { caught=$s; code=$rc; } ;; *) caught=$s; code=$rc ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_dst xown canary ($m) NOT caught in 40 seeds"; fail=1
    else echo "v2_dst xown canary ($m) caught (seed $caught, exit $code)"; fi
done
# 45: given-roots merges make and deepen no trie (simdisk: in-line merges;
# 46 and 47, the adoption's loads, run in tests/store/v2_kill.sh); 52: a
# given finalization that fails before its record is logged turns given
# mode on (v2_dst's vd_given_fail)
for c in 1 2 3 4 11 12 13 14 17 18 20 22 40 41 42 44 45 52 60 61; do
    m=c
    [ $c -gt 10 ] && m=C
    [ $c -gt 16 ] && m=U
    [ $c = 20 ] && m=C
    [ $c -gt 20 ] && m=D
    [ $c = 40 ] && m=u
    [ $c -gt 40 ] && m=G
    [ $c -ge 60 ] && m=p
    s=1; caught=0
    while [ $s -le 40 ] && [ $caught = 0 ]; do
        last=$(run "$T/v2_dst" $m $s 120 2 0 $c 2>&1 | tail -n 1)
        case "$last" in *" fail=0") ;; *) caught=$s ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_dst canary $c NOT caught in 40 seeds"; fail=1; else echo "v2_dst canary $c caught (seed $caught)"; fi
done
# 48-51: bucket records (48, 50, 51 on the fast path; 49 self-checked);
# each must fail with its exit code
for c in 48 49 50 51; do
    f=1
    want=116
    if [ $c = 49 ]; then f=0; want=119; fi
    s=1; caught=0; code=0
    while [ $s -le 40 ] && [ $caught = 0 ]; do
        out=$(run env TL_V2_RECHECK=9999 "$T/v2_dst" G $s 120 2 0 $c 1 0 0 0 0 0 0 0 0 $f 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        case "$last" in *" fail=0") [ $rc -eq 0 ] || { caught=$s; code=$rc; } ;; *) caught=$s; code=$rc ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_dst canary $c NOT caught in 40 seeds"; fail=1
    elif [ $code != $want ]; then echo "v2_dst canary $c caught (seed $caught) with exit $code, not $want"; fail=1
    else echo "v2_dst canary $c caught (seed $caught, exit $code)"; fi
done
# 55, 56: a slot iteration misused by the driver's read check: a second
# v2_slots_iter while one is open (store/v2.tl SlotIter) must halt with
# exit 110, not restart the open one's position; the layers in view set
# while one is open (store/v2_delta.tl v2l_it_drop, mode D) must halt with
# exit 111, not go on over the pages alone
for c in 55 56; do
    want=110; m=d
    [ $c = 56 ] && { want=111; m=D; }
    out=$(run "$T/v2_dst" $m 1 60 2 1 $c 2>&1); rc=$?
    if [ $rc != $want ]; then echo "v2_dst canary $c NOT caught: exit $rc, not $want: $(echo "$out" | tail -n 1)"; fail=1
    else echo "v2_dst canary $c caught (exit $rc)"; fi
done
# Readahead advice (TL_V2_FADV=1, store/v2.tl v2_fadv_open: POSIX_FADV_RANDOM
# on the datadir file after each open; the simulated disk takes it as a
# no-op): every mode's whole output alike with it off and on, and the
# driver's fadv line shows advices given and none refused. The whole
# script also runs with TL_V2_FADV set in the environment.
fr=0
fg=0
fb=0
for m in d c x D C X U V u G H I w p P; do
    for s in 1 2; do
        p=$((s % 2))
        ref=$(run env -u TL_V2_FADV "$T/v2_dst" $m $s $BLOCKS 2 $p 2>&1)
        out=$(run env TL_V2_FADV=1 "$T/v2_dst" $m $s $BLOCKS 2 $p 2>&1)
        fr=$((fr + 1))
        v=$(echo "$out" | sed -n 's/^v2_dst fadv given=\([0-9]*\) refused=\([0-9]*\)$/\1 \2/p' | tail -n 1)
        set -- ${v:-0 0}
        fg=$((fg + $1)); fb=$((fb + $2))
        [ "$(echo "$out" | grep -v '^v2_dst fadv ')" = "$ref" ] || { echo "v2_dst FAIL fadv $m seed $s pre $p: output differs from TL_V2_FADV=0"; fail=1; }
    done
done
echo "v2_dst fadv runs=$fr given=$fg refused=$fb"
[ $fg -ge $fr ] && [ $fb -eq 0 ] || { echo "v2_dst FAIL fadv: an open without its advice, or advices refused"; fail=1; }
# A reader's changed chunks (TL_V2_RDCH=2, store/v2.tl v2rc_*: kept chunks
# compared with their pages; store/v2_merge.tl v2m_dx_ix seals the chunks a
# delta adoption rewrote): every mode's whole output alike with it off and
# on (the simulated disk merges in line, so the switch must change nothing
# here; the forked readers and the delta run in tests/store/v2_rdch.sh and
# v2_kill.sh's file mode D). The whole script also runs with TL_V2_RDCH set
# in the environment.
rr=0
for m in d c x D C X U V u G H I w p P; do
    for s in 1 2; do
        p=$((s % 2))
        ref=$(run env -u TL_V2_RDCH "$T/v2_dst" $m $s $BLOCKS 2 $p 2>&1)
        out=$(run env TL_V2_RDCH=2 "$T/v2_dst" $m $s $BLOCKS 2 $p 2>&1)
        rr=$((rr + 1))
        [ "$(echo "$out" | grep -v '^v2_rdch ')" = "$(echo "$ref" | grep -v '^v2_rdch ')" ] || { echo "v2_dst FAIL rdch $m seed $s pre $p: output differs from TL_V2_RDCH=0"; fail=1; }
        case "$(echo "$out" | tail -n 1)" in *" fail=0") ;; *) echo "v2_dst FAIL rdch $m seed $s pre $p: $(echo "$out" | tail -n 1)"; fail=1 ;; esac
    done
done
echo "v2_dst rdch runs=$rr"
# Batched commit-data reads (TL_V2M_RDB=1, store/v2.tl v2_rdb_*): every mode's
# whole output alike with it off and on (including TL_V2_JOIN=1 and
# TL_V2_NRUN=1), batches > 0, and canary 8 (checksum bit flipped on a batched
# page before pf_page_ok) must fail.
br=0
bb=0
bp=0
for m in d c x D C X U V u G H I w p P; do
    for s in 1 2; do
        p=$((s % 2))
        ref=$(run env -u TL_V2M_RDB "$T/v2_dst" $m $s $BLOCKS 2 $p 2>&1)
        out=$(run env TL_V2M_RDB=1 "$T/v2_dst" $m $s $BLOCKS 2 $p 2>&1)
        br=$((br + 1))
        v=$(echo "$out" | sed -n 's/^v2_dst rdb batches=\([0-9]*\) pages=\([0-9]*\)$/\1 \2/p' | tail -n 1)
        set -- ${v:-0 0}
        bb=$((bb + $1)); bp=$((bp + $2))
        [ "$(echo "$out" | grep -v '^v2_dst rdb ')" = "$ref" ] || { echo "v2_dst FAIL rdb $m seed $s pre $p: output differs from TL_V2M_RDB=0"; fail=1; }
    done
done
for extra in "TL_V2_JOIN=1" "TL_V2_NRUN=1"; do
    ref=$(run env -u TL_V2M_RDB $extra "$T/v2_dst" c 1 $BLOCKS 2 0 0 1 0 0 0 0 0 0 0 0 0 0 8 2>&1)
    out=$(run env TL_V2M_RDB=1 $extra "$T/v2_dst" c 1 $BLOCKS 2 0 0 1 0 0 0 0 0 0 0 0 0 0 8 2>&1)
    br=$((br + 1))
    [ "$(echo "$out" | grep -v '^v2_dst rdb ')" = "$ref" ] || { echo "v2_dst FAIL rdb+$extra: output differs from TL_V2M_RDB=0"; fail=1; }
done
echo "v2_dst rdb runs=$br batches=$bb pages=$bp"
[ $bb -gt 0 ] && [ $bp -gt 0 ] || { echo "v2_dst FAIL rdb: no batched reads issued"; fail=1; }
s=1; caught=0
while [ $s -le 20 ] && [ $caught = 0 ]; do
    last=$(run env TL_V2M_RDB=1 "$T/v2_dst" c $s 80 2 0 8 2>&1 | tail -n 1)
    case "$last" in *" fail=0") ;; *) caught=$s ;; esac
    s=$((s + 1))
done
if [ $caught = 0 ]; then echo "v2_dst canary 8 (rdb checksum) NOT caught in 20 seeds"; fail=1; else echo "v2_dst canary 8 caught (seed $caught)"; fi
[ $fail -eq 0 ] && echo "v2_dst PASS"
exit $fail

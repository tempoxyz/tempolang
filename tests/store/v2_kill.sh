#!/bin/sh
# Datadir v2's M2 path on a real file (docs/DISK_NODE.md 5, 7): merges in a
# forked process, adopted at later blocks, and forked readers on epochs.
#  1. store/drivers/v2_dst.tl's mode K (built over store/v2_file.tl and
#     v2_wal_file.tl) finalizes blocks into state.v2 and wal.v2, printing
#     "ack b" once each is acknowledged; it is killed (SIGKILL) at random
#     times and restarted KILLS times. Each restart replays the WAL and must
#     open at the last acknowledged block or the one after it, with every
#     root, account, slot and code equal to the model rebuilt from blocks
#     1..B; then a last run finishes all BLOCKS and closes clean. The
#     datadir starts without a WAL (as an import leaves it), so the first
#     open writes its WAL id from a fresh process; it is opened twice with
#     no blocks before the kills (the superblock that names the WAL must
#     name the meta chain too). Mode K pre-writes a fresh WAL's ring with
#     zeros (v2w_prewrite, as the front's nodes run): the file must be the
#     ring's size written once, at the first open only, and every replay
#     after it must stop at the zeros.
#  2. Mode D on a file: every root against mpt_mem, reads against the
#     model, reopens that kill a merge in flight, and forked readers that
#     check their stale view after two adoptions; SEEDS seeds at buckets 2
#     and 4, with and without preimages.
#  3. A WAL file copied from another datadir is refused (code 16; canary
#     19, v2w_canary 9, accepts it), and a datadir not named state.v2 gets
#     its own WAL beside it (<name>.wal).
#     Every other forked reader of mode D advances to the node's newest
#     view (store/v2_merge.tl v2e_advance, shared delta layers) and checks
#     every account and slot against the digest the node published for the
#     view's newest block; at least one must match across an adoption, and
#     with SEEDS >= 3 at least one pending layer (v2_pub_pending) must equal
#     its block's final layer. Canary 30 (an advance keeps the old index)
#     and 23 (the node ignores pins) must fail.
#     The same readers again with TL_V2_RDCH=1 and 2 (store/v2.tl: an
#     advance reads again only the index chunks the merges rewrote; 2
#     compares every kept chunk with its page), alike; canary 7 (v2_canary
#     7: a changed chunk kept as it was) must fail.
#  4. The adoption canaries (v2w_canary 5, 6 as 15, 16: reader epochs
#     ignored; TT page ids kept from the fork): each must fail at some seed
#     of up to 12.
#  5. Modes G and H on a file: every block finalized with the model's root
#     and no v2 root (store/v2_wal.tl v2_finalize_given); each forked merge
#     roots its layers over the pages, must reach the given root, exports
#     its summary changes and the node imports them at the adoption
#     (store/v2_merge.tl v2g_adopt), and loads every trie the merge made or
#     deepened from the new superblock's TT pages. Canaries 41 (the
#     adoption skips the import), 45 (no merge makes or deepens a trie), 46
#     (the adoption loads none) and 47 (it keeps the node's trie of an owner
#     the merge made again at the same depth) must fail.
#  6. Bucket records on a file (store/v2_merge.tl v2g_buckets): the runs
#     of 5 self-check every forked merge's records against its rebuild;
#     G and H again with the records installed unchecked
#     (TL_V2_RECHECK=9999, argument 16); canaries 48-51 (as
#     tests/store/v2_dst.sh's) must fail with their exit codes.
#  7. Page join on a file (TL_V2_JOIN=1, index chunks of 8 entries):
#     mode D's forked merges join pages while forked readers hold the
#     pages they replace; canary 6 (the absorbed page freed at once, so a
#     merge writes over a page readers and the node still name) must fail.
# Usage: sh tests/store/v2_kill.sh [KILLS] [BLOCKS] [SEED] [SEEDS]
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
KILLS=${1:-20}
BLOCKS=${2:-3000}
SEED=${3:-5}
SEEDS=${4:-3}
T=${TMPDIR:-/tmp}/tl-store-v2k.$$
mkdir -p "$T/d"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
"$TLC" build0 src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/ndb_ck_none.tl $S/v2_nrun.tl $S/v2_file.tl $S/v2_wal_file.tl $S/uring.tl $S/v2_file_batch.tl $S/drivers/v2_dst.tl -o "$T/v2k" >/dev/null || { echo "v2_kill build FAILED"; exit 1; }
fail=0
acked=0
made=$("$T/v2k" K $SEED $BLOCKS 2 1 "$T/d/state.v2" 1 1 2>&1)
[ "$made" = "made 0" ] || { echo "v2_kill FAIL making the datadir: $made"; fail=1; }
# an open that adds the WAL and finalizes nothing, then another open: the
# superblock that names the WAL must name the meta chain too
for i in 1 2; do
    out=$("$T/v2k" K $SEED 0 2 1 "$T/d/state.v2" 2>&1)
    o=$(echo "$out" | head -n 1)
    [ "$o" = "open 0 ok" ] || { echo "v2_kill FAIL open $i without blocks: $o"; fail=1; }
    # the first open writes the whole ring (two 2 MiB halves) with zeros,
    # the second (the WAL has its id) nothing
    pw=$(echo "$out" | sed -n 's/^prewrite //p')
    if [ $i = 1 ]; then w=4194304; else w=; fi
    [ "$pw" = "$w" ] || { echo "v2_kill FAIL open $i pre-wrote '$pw' (want '$w')"; fail=1; }
done
k=1
while [ $k -le $KILLS ]; do
    "$T/v2k" K $SEED $BLOCKS 2 1 "$T/d/state.v2" > "$T/out.$k" 2>&1 &
    pid=$!
    # 50-650 ms: some kills land in the replay, most in appends and merges
    ms=$(( (k * 7919 + SEED * 104729) % 600 + 50 ))
    sleep "0.$(printf '%03d' $ms)"
    kill -9 $pid 2>/dev/null
    wait $pid 2>/dev/null
    first=$(head -n 1 "$T/out.$k")
    case "$first" in
        "open "*" ok")
            got=$(echo "$first" | cut -d' ' -f2)
            if [ "$got" -lt "$acked" ] || [ "$got" -gt $((acked + 1)) ]; then
                echo "v2_kill FAIL kill $k: opened at $got, last ack $acked"; fail=1
            fi
            # the open is durable too: a run killed after its next block's
            # commit but before that ack reopens one past it
            acked=$got ;;
        "") ;;
        *) echo "v2_kill FAIL kill $k: $first"; fail=1 ;;
    esac
    last=$(grep '^ack ' "$T/out.$k" | tail -n 1 | cut -d' ' -f2)
    [ -n "$last" ] && acked=$last
    k=$((k + 1))
done
"$T/v2k" K $SEED $BLOCKS 2 1 "$T/d/state.v2" > "$T/out.end" 2>&1
rc=$?
first=$(head -n 1 "$T/out.end")
got=$(echo "$first" | cut -d' ' -f2)
case "$first" in "open "*" ok") ;; *) echo "v2_kill FAIL last open: $first"; fail=1 ;; esac
if [ "$rc" -ne 0 ] || [ "$(tail -n 1 "$T/out.end")" != done ]; then echo "v2_kill FAIL last run rc=$rc: $(tail -n 1 "$T/out.end")"; fail=1; fi
if [ "$got" -lt "$acked" ] 2>/dev/null || [ "$got" -gt $((acked + 1)) ] 2>/dev/null; then echo "v2_kill FAIL last open at $got, last ack $acked"; fail=1; fi
echo "v2_kill kills=$KILLS last_ack=$acked reopened=$got blocks=$BLOCKS $(grep '^v2_dst merges' "$T/out.end" | cut -d' ' -f3-)"
# a WAL file that holds another datadir's records is refused (16), and
# canary 19 (v2w_canary 9: accepted) must be caught; a second datadir in
# the same directory gets its own WAL (x.v2.wal), never the first one's
mkdir -p "$T/e"
"$T/v2k" K $SEED 0 2 1 "$T/e/state.v2" 1 1 >/dev/null 2>&1
o=$("$T/v2k" K $SEED 0 2 1 "$T/e/state.v2" 2>&1 | head -n 1)
[ "$o" = "open 0 ok" ] || { echo "v2_kill FAIL second datadir open: $o"; fail=1; }
"$T/v2k" K $SEED 0 2 1 "$T/d/x.v2" 1 1 >/dev/null 2>&1
o=$("$T/v2k" K $SEED 0 2 1 "$T/d/x.v2" 2>&1 | head -n 1)
[ "$o" = "open 0 ok" ] && [ -f "$T/d/x.v2.wal" ] || { echo "v2_kill FAIL datadir beside state.v2: $o"; fail=1; }
cp "$T/d/wal.v2" "$T/e/wal.v2"
o=$("$T/v2k" K $SEED 0 2 1 "$T/e/state.v2" 2>&1 | head -n 1)
[ "$o" = "o16" ] || { echo "v2_kill FAIL another datadir's WAL: $o"; fail=1; }
o=$("$T/v2k" K $SEED 0 2 1 "$T/e/state.v2" 1 0 0 19 2>&1 | head -n 1)
[ "$o" = "o16" ] && { echo "v2_kill canary 19 NOT caught"; fail=1; }
o=$("$T/v2k" K $SEED 0 2 1 "$T/d/state.v2" 2>&1 | head -n 1)
case "$o" in "open "*" ok") ;; *) echo "v2_kill FAIL reopen after the WAL checks: $o"; fail=1 ;; esac
echo "v2_kill wal owner checked"
# mode D on a file: forked merges and readers
runs=0
fresh=0
pend=0
s=1
while [ $s -le $SEEDS ]; do
    for b in 2 4; do
        for p in 0 1; do
            rm -f "$T/f.v2" "$T/f.v2.wal"
            out=$("$T/v2k" D $s 150 $b $p 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            runs=$((runs + 1))
            f=$(echo "$out" | sed -n 's/^v2_dst merges .* fresh=\([0-9]*\).*/\1/p')
            fresh=$((fresh + ${f:-0}))
            q=$(echo "$out" | sed -n 's/^v2_dst merges .* pending=\([0-9]*\).*/\1/p')
            pend=$((pend + ${q:-0}))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL D seed $s bucket $b pre $p rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_kill FAIL D seed $s bucket $b pre $p rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
        done
    done
    echo "$out" | grep '^v2_dst merges'
    s=$((s + 1))
done
echo "v2_kill file D runs=$runs advancing readers=$fresh pending checks=$pend"
[ "$SEEDS" -eq 0 ] || [ "$fresh" -gt 0 ] || { echo "v2_kill FAIL no advancing reader matched across an adoption"; fail=1; }
[ "$SEEDS" -lt 3 ] || [ "$pend" -gt 0 ] || { echo "v2_kill FAIL no pending layer was checked against its final layer"; fail=1; }
# the same readers reloading only the index chunks a merge rewrote
# (store/v2.tl TL_V2_RDCH=1, and 2: every kept chunk compared with its
# page, a reader that finds one unlike it fails): alike; canary 7 (v2_canary 7: each load
# keeps one changed slot-index chunk as it was) must fail
for e in 1 2; do
    s=1
    while [ $s -le $SEEDS ]; do
        for b in 2 4; do
            rm -f "$T/f.v2" "$T/f.v2.wal"
            out=$(env TL_V2_RDCH=$e "$T/v2k" D $s 150 $b 1 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL D TL_V2_RDCH=$e seed $s bucket $b rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_kill FAIL D TL_V2_RDCH=$e seed $s bucket $b rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
        done
        s=$((s + 1))
    done
    echo "v2_kill file D TL_V2_RDCH=$e: $(echo "$out" | grep '^v2_dst merges' | cut -d' ' -f3-); $(echo "$out" | grep '^v2_rdch reader' | tail -n 1)"
done
s=1; caught=0
while [ $s -le 12 ] && [ $caught = 0 ]; do
    rm -f "$T/f.v2" "$T/f.v2.wal"
    last=$(env TL_V2_RDCH=1 "$T/v2k" D $s 150 2 1 7 1 0 0 "$T/f.v2" 2>&1 | tail -n 1)
    case "$last" in *" fail=0") ;; *) caught=$s ;; esac
    s=$((s + 1))
done
if [ $caught = 0 ]; then echo "v2_kill canary 7 (TL_V2_RDCH=1) NOT caught in 12 seeds"; fail=1; else echo "v2_kill canary 7 (TL_V2_RDCH=1) caught (seed $caught)"; fi
for c in 15 16 23 30; do
    s=1; caught=0
    while [ $s -le 12 ] && [ $caught = 0 ]; do
        rm -f "$T/f.v2" "$T/f.v2.wal"
        last=$("$T/v2k" D $s 150 2 1 $c 1 0 0 "$T/f.v2" 2>&1 | tail -n 1)
        case "$last" in *" fail=0") ;; *) caught=$s ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_kill canary $c NOT caught in 12 seeds"; fail=1; else echo "v2_kill canary $c caught (seed $caught)"; fi
done
# page join on a file: forked merges join, forked readers check
s=1
while [ $s -le $SEEDS ]; do
    for p in 0 1; do
        rm -f "$T/f.v2" "$T/f.v2.wal"
        out=$(env TL_V2_JOIN=1 "$T/v2k" D $s 150 2 $p 0 1 0 0 "$T/f.v2" 0 0 0 0 0 0 0 8 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        case "$last" in
            *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL join D seed $s pre $p rc=$rc: $last"; fail=1; } ;;
            *) echo "v2_kill FAIL join D seed $s pre $p rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
        esac
    done
    s=$((s + 1))
done
s=1; caught=0
while [ $s -le 12 ] && [ $caught = 0 ]; do
    rm -f "$T/f.v2" "$T/f.v2.wal"
    last=$(env TL_V2_JOIN=1 "$T/v2k" D $s 150 2 1 6 1 0 0 "$T/f.v2" 0 0 0 0 0 0 0 8 2>&1 | tail -n 1)
    case "$last" in *" fail=0") ;; *) caught=$s ;; esac
    s=$((s + 1))
done
if [ $caught = 0 ]; then echo "v2_kill canary 6 (join) NOT caught in 12 seeds"; fail=1; else echo "v2_kill canary 6 (join) caught (seed $caught)"; fi
# readahead advice on a file (TL_V2_FADV=1: POSIX_FADV_RANDOM after each
# open of the datadir file; forked merges and readers inherit the open file
# description): mode D passes, every open advised and none refused; with
# strace on the host, the fadvise64 calls it sees are those (all RANDOM),
# and none with it off
fg=0
fb=0
s=1
while [ $s -le $SEEDS ]; do
    rm -f "$T/f.v2" "$T/f.v2.wal"
    out=$(env TL_V2_FADV=1 "$T/v2k" D $s 150 2 $((s % 2)) 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    case "$last" in
        *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL fadv D seed $s rc=$rc: $last"; fail=1; } ;;
        *) echo "v2_kill FAIL fadv D seed $s rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
    esac
    v=$(echo "$out" | sed -n 's/^v2_dst fadv given=\([0-9]*\) refused=\([0-9]*\)$/\1 \2/p' | tail -n 1)
    set -- ${v:-0 0}
    [ "$1" -ge 1 ] || { echo "v2_kill FAIL fadv D seed $s: no advice given"; fail=1; }
    fg=$((fg + $1)); fb=$((fb + $2))
    s=$((s + 1))
done
[ $fb -eq 0 ] || { echo "v2_kill FAIL fadv: $fb advices refused"; fail=1; }
if command -v strace >/dev/null 2>&1; then
    rm -f "$T/f.v2" "$T/f.v2.wal"
    out=$(env TL_V2_FADV=1 strace -f -qq -e trace=fadvise64 -o "$T/fadv.st" "$T/v2k" D 1 60 2 1 0 1 0 0 "$T/f.v2" 2>&1)
    v=$(echo "$out" | sed -n 's/^v2_dst fadv given=\([0-9]*\) .*/\1/p' | tail -n 1)
    n=$(grep -c 'fadvise64(.*POSIX_FADV_RANDOM) = 0' "$T/fadv.st")
    a=$(grep -c 'fadvise64(' "$T/fadv.st")
    if [ "${v:-0}" -ge 1 ] && [ "$n" = "$v" ] && [ "$a" = "$n" ]; then echo "v2_kill fadv strace: $n fadvise64 RANDOM calls, as advised"; else echo "v2_kill FAIL fadv strace: given=$v random=$n all=$a"; fail=1; fi
    rm -f "$T/f.v2" "$T/f.v2.wal"
    strace -f -qq -e trace=fadvise64 -o "$T/fadv0.st" env -u TL_V2_FADV "$T/v2k" D 1 60 2 1 0 1 0 0 "$T/f.v2" > /dev/null 2>&1
    a=$(grep -c 'fadvise64(' "$T/fadv0.st")
    [ "$a" = 0 ] && echo "v2_kill fadv off: no fadvise64 calls" || { echo "v2_kill FAIL fadv off: $a fadvise64 calls"; fail=1; }
fi
echo "v2_kill file D TL_V2_FADV=1 given=$fg refused=$fb"
# given roots on a file: forked merges export, adoptions import, and load
# from the new superblock's TT pages every trie the merge made or deepened
# (their count must not be 0 over the runs)
gr=0
gl=0
gch=0
s=1
while [ $s -le $SEEDS ]; do
    for m in G H; do
        for b in 2 4; do
            rm -f "$T/f.v2" "$T/f.v2.wal"
            out=$("$T/v2k" $m $s 150 $b $((s % 2)) 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            gr=$((gr + 1))
            gl=$((gl + $(echo "$out" | grep '^v2_dst given' | sed -n 's/.* loads=\([0-9]*\).*/\1/p' | tail -n 1)))
            gch=$((gch + $(echo "$out" | sed -n 's/^v2_dst flat .* checks=\([0-9]*\).*/\1/p' | tail -n 1)))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL $m seed $s bucket $b rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_kill FAIL $m seed $s bucket $b rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
        done
    done
    s=$((s + 1))
done
echo "v2_kill file given-root runs=$gr tries loaded at adoptions=$gl $(echo "$out" | grep '^v2_dst given' | cut -d' ' -f3-)"
[ "$gl" -gt 0 ] || { echo "v2_kill FAIL: no adoption loaded a trie the merge made"; fail=1; }
[ "$gch" -gt 0 ] || { echo "v2_kill FAIL: no forked merge checked a bucket record"; fail=1; }
# the records installed unchecked by the forked merges
fr=0
fin=0
s=1
while [ $s -le $SEEDS ]; do
    for m in G H; do
        for b in 2 4; do
            rm -f "$T/f.v2" "$T/f.v2.wal"
            out=$(env TL_V2_RECHECK=9999 "$T/v2k" $m $s 150 $b $((s % 2)) 0 1 0 0 "$T/f.v2" 0 0 0 0 0 1 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            fr=$((fr + 1))
            fin=$((fin + $(echo "$out" | sed -n 's/^v2_dst flat installs=\([0-9]*\).*/\1/p' | tail -n 1)))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL records $m seed $s bucket $b rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_kill FAIL records $m seed $s bucket $b rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
        done
    done
    s=$((s + 1))
done
echo "v2_kill file bucket-record runs=$fr installed=$fin (self-checked before: $gch)"
[ "$fin" -gt 0 ] || { echo "v2_kill FAIL: no forked merge installed a bucket record"; fail=1; }
for c in 48 49 50 51; do
    f=1
    want=116
    if [ $c = 49 ]; then f=0; want=119; fi
    s=1; caught=0; code=0
    while [ $s -le 12 ] && [ $caught = 0 ]; do
        rm -f "$T/f.v2" "$T/f.v2.wal"
        out=$(env TL_V2_RECHECK=9999 "$T/v2k" G $s 150 2 1 $c 1 0 0 "$T/f.v2" 0 0 0 0 0 $f 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        case "$last" in *" fail=0") [ $rc -eq 0 ] || { caught=$s; code=$rc; } ;; *) caught=$s; code=$rc ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_kill canary $c NOT caught in 12 seeds"; fail=1
    elif [ $code != $want ]; then echo "v2_kill canary $c caught (seed $caught) with exit $code, not $want"; fail=1
    else echo "v2_kill canary $c caught (seed $caught, exit $code)"; fi
done
# 45 no trie made or deepened by a merge, 46 none loaded at the adoption,
# 47 a trie made again at its depth kept with its stale summaries (43, a
# wiped owner's trie kept, is retired: a given-roots merge's own
# v2_commit_tries drops wiped owners' tries as every finalization does)
for c in 41 45 46 47; do
    s=1; caught=0
    while [ $s -le 12 ] && [ $caught = 0 ]; do
        rm -f "$T/f.v2" "$T/f.v2.wal"
        last=$("$T/v2k" G $s 150 2 1 $c 1 0 0 "$T/f.v2" 2>&1 | tail -n 1)
        case "$last" in *" fail=0") ;; *) caught=$s ;; esac
        s=$((s + 1))
    done
    if [ $caught = 0 ]; then echo "v2_kill canary $c NOT caught in 12 seeds"; fail=1; else echo "v2_kill canary $c caught (seed $caught)"; fi
done
# The owner run on a file (store/v2.tl v2nr_, TL_V2_NRUN=1: forked merges
# rewrite the run owner's pages whole and packed): mode K killed (SIGKILL)
# KILLS / 2 times during those merges and reopened at the last ack or the
# one after; then D, G and H with every page written decoded back
# (TL_V2_NRUN_CHECK=1).
rm -rf "$T/n"; mkdir -p "$T/n"
acked=0
TL_V2_NRUN=1 "$T/v2k" K $SEED $BLOCKS 2 1 "$T/n/state.v2" 1 1 > /dev/null 2>&1
k=1
while [ $k -le $((KILLS / 2)) ]; do
    TL_V2_NRUN=1 TL_V2_NRUN_CHECK=1 "$T/v2k" K $SEED $BLOCKS 2 1 "$T/n/state.v2" > "$T/out.n$k" 2>&1 &
    pid=$!
    ms=$(( (k * 7919 + SEED * 104729) % 600 + 50 ))
    sleep "0.$(printf '%03d' $ms)"
    kill -9 $pid 2>/dev/null
    wait $pid 2>/dev/null
    first=$(head -n 1 "$T/out.n$k")
    case "$first" in
        "open "*" ok")
            got=$(echo "$first" | cut -d' ' -f2)
            if [ "$got" -lt "$acked" ] || [ "$got" -gt $((acked + 1)) ]; then
                echo "v2_kill FAIL nrun kill $k: opened at $got, last ack $acked"; fail=1
            fi
            acked=$got ;;
        "") ;;
        *) echo "v2_kill FAIL nrun kill $k: $first"; fail=1 ;;
    esac
    last=$(grep '^ack ' "$T/out.n$k" | tail -n 1 | cut -d' ' -f2)
    [ -n "$last" ] && acked=$last
    k=$((k + 1))
done
out=$(TL_V2_NRUN=1 TL_V2_NRUN_CHECK=1 "$T/v2k" K $SEED $BLOCKS 2 1 "$T/n/state.v2" 2>&1); rc=$?
first=$(echo "$out" | head -n 1)
case "$first" in "open "*" ok") ;; *) echo "v2_kill FAIL nrun last open: $first"; fail=1 ;; esac
if [ "$rc" -ne 0 ] || [ "$(echo "$out" | tail -n 1)" != done ]; then echo "v2_kill FAIL nrun last run rc=$rc: $(echo "$out" | tail -n 1)"; fail=1; fi
echo "v2_kill nrun kills=$((KILLS / 2)) last_ack=$acked $(echo "$out" | grep '^v2_dst nrun' | cut -d' ' -f3-)"
nr=0
for n in 1; do
    s=1
    while [ $s -le $SEEDS ]; do
        for m in D G H; do
            rm -f "$T/f.v2" "$T/f.v2.wal"
            out=$(env TL_V2_NRUN=$n TL_V2_NRUN_CHECK=1 "$T/v2k" $m $s 150 2 $((s % 2)) 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            nr=$((nr + 1))
            case "$last" in
                *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL nrun $n $m seed $s rc=$rc: $last"; fail=1; } ;;
                *) echo "v2_kill FAIL nrun $n $m seed $s rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
            esac
        done
        s=$((s + 1))
    done
done
echo "v2_kill file nrun runs=$nr"
# The external storage-root owner on a file (store/v2.tl v2_config_xown;
# the driver's TL_V2_DST_XOWN=1: account 5's storage root given, its slots
# never in v2): mode K killed KILLS / 2 times and reopened at the last ack
# or the one after (recovery restages each record's given root from its
# header), every root and read the model's; then D, G and H with forked
# merges and adoptions; the canary (TL_V2X_CAN=1: a forked merge roots the
# owner from its pages' record) must fail.
rm -rf "$T/x"; mkdir -p "$T/x"
acked=0
TL_V2_DST_XOWN=1 "$T/v2k" K $SEED $BLOCKS 2 1 "$T/x/state.v2" 1 1 > /dev/null 2>&1
k=1
while [ $k -le $((KILLS / 2)) ]; do
    TL_V2_DST_XOWN=1 "$T/v2k" K $SEED $BLOCKS 2 1 "$T/x/state.v2" > "$T/out.x$k" 2>&1 &
    pid=$!
    ms=$(( (k * 7919 + SEED * 104729) % 600 + 50 ))
    sleep "0.$(printf '%03d' $ms)"
    kill -9 $pid 2>/dev/null
    wait $pid 2>/dev/null
    first=$(head -n 1 "$T/out.x$k")
    case "$first" in
        "open "*" ok")
            got=$(echo "$first" | cut -d' ' -f2)
            if [ "$got" -lt "$acked" ] || [ "$got" -gt $((acked + 1)) ]; then
                echo "v2_kill FAIL xown kill $k: opened at $got, last ack $acked"; fail=1
            fi
            acked=$got ;;
        "") ;;
        *) echo "v2_kill FAIL xown kill $k: $first"; fail=1 ;;
    esac
    last=$(grep '^ack ' "$T/out.x$k" | tail -n 1 | cut -d' ' -f2)
    [ -n "$last" ] && acked=$last
    k=$((k + 1))
done
out=$(TL_V2_DST_XOWN=1 "$T/v2k" K $SEED $BLOCKS 2 1 "$T/x/state.v2" 2>&1); rc=$?
first=$(echo "$out" | head -n 1)
got=$(echo "$first" | cut -d' ' -f2)
case "$first" in "open "*" ok") ;; *) echo "v2_kill FAIL xown last open: $first"; fail=1 ;; esac
if [ "$rc" -ne 0 ] || [ "$(echo "$out" | tail -n 1)" != done ]; then echo "v2_kill FAIL xown last run rc=$rc: $(echo "$out" | tail -n 1)"; fail=1; fi
if [ "$got" -lt "$acked" ] 2>/dev/null || [ "$got" -gt $((acked + 1)) ] 2>/dev/null; then echo "v2_kill FAIL xown last open at $got, last ack $acked"; fail=1; fi
echo "v2_kill xown kills=$((KILLS / 2)) last_ack=$acked reopened=$got $(echo "$out" | grep '^v2_dst xown' | cut -d' ' -f3-)"
xr=0
s=1
while [ $s -le $SEEDS ]; do
    for m in D G H; do
        rm -f "$T/f.v2" "$T/f.v2.wal"
        out=$(env TL_V2_DST_XOWN=1 "$T/v2k" $m $s 150 2 $((s % 2)) 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
        last=$(echo "$out" | tail -n 1)
        xr=$((xr + 1))
        case "$last" in
            *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL xown $m seed $s rc=$rc: $last"; fail=1; } ;;
            *) echo "v2_kill FAIL xown $m seed $s rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
        esac
    done
    s=$((s + 1))
done
echo "v2_kill file xown runs=$xr"
s=1; caught=0; code=0
while [ $s -le 12 ] && [ $caught = 0 ]; do
    rm -f "$T/f.v2" "$T/f.v2.wal"
    out=$(env TL_V2_DST_XOWN=1 TL_V2X_CAN=1 "$T/v2k" G $s 150 2 1 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    case "$last" in *" fail=0") [ $rc -eq 0 ] || { caught=$s; code=$rc; } ;; *) caught=$s; code=$rc ;; esac
    s=$((s + 1))
done
if [ $caught = 0 ]; then echo "v2_kill xown canary NOT caught in 12 seeds"; fail=1; else echo "v2_kill xown canary caught (seed $caught, exit $code)"; fi
# Batched commit-data reads on a real file (TL_V2M_RDB=1): byte-identical .v2
# datadir output vs TL_V2M_RDB=0 (plain and TL_V2_NRUN=1), forked-merger runs
# with io_uring opened in v2m_child, and canary 8 (checksum bit flipped on a
# batched page in the merger child) caught.
for n in 0 1; do
    rm -f "$T/r0.v2" "$T/r0.v2.wal" "$T/r1.v2" "$T/r1.v2.wal"
    o0=$(env -u TL_V2M_RDB TL_V2_NRUN=$n "$T/v2k" c 1 80 2 0 0 1 0 0 "$T/r0.v2" 2>&1); rc0=$?
    o1=$(env TL_V2M_RDB=1 TL_V2_NRUN=$n "$T/v2k" c 1 80 2 0 0 1 0 0 "$T/r1.v2" 2>&1); rc1=$?
    if [ $rc0 -ne 0 ] || [ $rc1 -ne 0 ] || ! cmp -s "$T/r0.v2" "$T/r1.v2"; then
        echo "v2_kill FAIL rdb byte-identical nrun=$n (rc0=$rc0 rc1=$rc1)"; fail=1
    fi
done
rk=0
for m in D G H; do
    rm -f "$T/f.v2" "$T/f.v2.wal"
    out=$(env TL_V2M_RDB=1 TL_V2_NRUN=1 TL_V2_NRUN_CHECK=1 "$T/v2k" $m 1 120 2 1 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    rk=$((rk + 1))
    case "$last" in
        *" fail=0") [ $rc -eq 0 ] || { echo "v2_kill FAIL rdb $m rc=$rc: $last"; fail=1; } ;;
        *) echo "v2_kill FAIL rdb $m rc=$rc: $last"; echo "$out" | head -3; fail=1 ;;
    esac
done
echo "v2_kill file rdb runs=$rk (byte-identical c nrun=0,1 ok)"
s=1; caught=0
while [ $s -le 12 ] && [ $caught = 0 ]; do
    rm -f "$T/f.v2" "$T/f.v2.wal"
    out=$(env TL_V2M_RDB=1 "$T/v2k" D $s 120 2 0 8 1 0 0 "$T/f.v2" 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    case "$last" in *" fail=0") [ $rc -eq 0 ] || caught=$s ;; *) caught=$s ;; esac
    s=$((s + 1))
done
if [ $caught = 0 ]; then echo "v2_kill canary 8 (rdb forked child checksum) NOT caught in 12 seeds"; fail=1; else echo "v2_kill canary 8 caught (seed $caught)"; fi
[ $fail -eq 0 ] && echo "v2_kill PASS"
exit $fail

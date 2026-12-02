#!/bin/sh
# Datadir v2's delta adoption at scale (store/v2_merge.tl v2m_adopt, the
# merger child's export): store/drivers/v2_dx.tl fills a file datadir with
# OWNERS x SLOTS slots through the WAL, then changes TOUCH random slots a
# block (a fifth deleted) with a forked merge every K blocks, so the index
# has many chunks and each merge rewrites some of them. Every adoption must
# take the child's delta (none whole) and rebuild only some chunks from the
# child's index ops (others kept; arm 3 ignores the ops and reads the
# changed chunks from their pages instead), and match the adopted
# superblock read whole (v2m_dx_verify: every page named, free or retired
# exactly once, every chunk equal to its page); every slot is read back
# before and after a clean close and reopen. Then store/drivers/v2_dst.tl's
# mode D on a file (tries promoted and deepened after a fork), checked the
# same way. The canary (62: the export omits a page the child freed) must
# be found by the check (vbad > 0: those adoptions read whole instead) with
# every slot still read back right (fail=0). The driver's arms run with
# the owner run off (TL_V2_NRUN=0) and packed (TL_V2_NRUN=1, store/v2.tl
# v2nr_: the run owner is the owner with the most slots, and every page
# the run rewrite writes is decoded back, TL_V2_NRUN_CHECK=1); packed, some
# runs must be rewritten (nr_runs > 0).
# Usage: sh tests/store/v2_dx.sh [SEEDS]
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
SEEDS=${1:-2}
T=${TMPDIR:-/tmp}/tl-store-v2dx.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
"$TLC" build0 src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/ndb_ck_none.tl $S/v2_nrun.tl $S/v2_file.tl $S/v2_wal_file.tl $S/uring.tl $S/v2_file_batch.tl $S/drivers/v2_dx.tl -o "$T/v2dx" >/dev/null || { echo "v2_dx build FAILED"; exit 1; }
fail=0
val() { echo "$1" | sed -n "s/.* $2=\([0-9]*\).*/\1/p"; }
s=1
while [ $s -le $SEEDS ]; do
    # arm 0: the child's index ops applied; arm 3: its record ignored, the
    # changed chunks read from their pages; each with the owner run off
    # and packed
    for nr in 0 1; do
        for arm in 0 3; do
            rm -rf "$T/d"; mkdir -p "$T/d"
            out=$(cd "$T/d" && TL_V2_NRUN=$nr TL_V2_NRUN_CHECK=$nr "$T/v2dx" state.v2 $s 8 60000 48 20 4 $arm 2>&1); rc=$?
            last=$(echo "$out" | tail -n 1)
            echo "v2_dx seed $s nrun $nr arm $arm: $last"
            d=$(val "$last" delta); w=$(val "$last" whole); rr=$(val "$last" reread); rb=$(val "$last" rebuilt); ch=$(val "$last" chunks); runs=$(val "$last" nr_runs)
            case "$last" in
                *" fail=0"*) [ $rc -eq 0 ] || { echo "v2_dx FAIL seed $s nrun $nr arm $arm rc=$rc"; fail=1; } ;;
                *) echo "v2_dx FAIL seed $s nrun $nr arm $arm rc=$rc: $(echo "$out" | head -n 3 | tr '\n' ' ')"; fail=1 ;;
            esac
            [ "${d:-0}" -gt 0 ] && [ "${w:-1}" -eq 0 ] || { echo "v2_dx FAIL seed $s nrun $nr arm $arm: delta=$d whole=$w (every adoption must take the delta)"; fail=1; }
            if [ $arm = 0 ]; then n=${rb:-0}; z=${rr:-1}; else n=${rr:-0}; z=${rb:-1}; fi
            [ "$n" -gt 0 ] && [ "$n" -lt "${ch:-0}" ] && [ "$z" -eq 0 ] || { echo "v2_dx FAIL seed $s nrun $nr arm $arm: rebuilt=$rb reread=$rr of chunks=$ch (some chunks taken the arm's way, others kept)"; fail=1; }
            # the packed rewrite ran (nr_runs: the owner's runs rewritten), and only with it on
            if [ $nr = 1 ]; then
                [ "${runs:-0}" -gt 0 ] || { echo "v2_dx FAIL seed $s nrun 1 arm $arm: nr_runs=$runs (the owner's run never rewritten)"; fail=1; }
            else
                [ "${runs:-1}" -eq 0 ] || { echo "v2_dx FAIL seed $s nrun 0 arm $arm: nr_runs=$runs"; fail=1; }
            fi
        done
    done
    s=$((s + 1))
done
# store/drivers/v2_dst.tl's mode D on a file, checked the same way: tries
# promoted and deepened by the node after a fork, so the adopted superblock
# names TT pages under tries the node no longer holds (the orphans the next
# merge must free, store/v2_merge.tl v2m_or_add; without them the next
# adoption's check finds those pages lost)
"$TLC" build0 src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/ndb_ck_none.tl $S/v2_nrun.tl $S/v2_file.tl $S/v2_wal_file.tl $S/uring.tl $S/v2_file_batch.tl $S/drivers/v2_dst.tl -o "$T/v2k" >/dev/null || { echo "v2_dx v2_dst build FAILED"; exit 1; }
s=1
while [ $s -le $SEEDS ]; do
    rm -f "$T/f.v2" "$T/f.v2.wal"
    out=$("$T/v2k" D $s 150 2 1 0 1 0 0 "$T/f.v2" 2>&1); rc=$?
    last=$(echo "$out" | tail -n 1)
    case "$last" in
        *" fail=0") [ $rc -eq 0 ] && echo "v2_dx D seed $s: $(echo "$out" | grep '^v2_dst merges' | cut -d' ' -f3-)" || { echo "v2_dx FAIL D seed $s rc=$rc"; fail=1; } ;;
        *) echo "v2_dx FAIL D seed $s rc=$rc: $last"; fail=1 ;;
    esac
    s=$((s + 1))
done
rm -rf "$T/d"; mkdir -p "$T/d"
(cd "$T/d" && "$T/v2dx" state.v2 1 8 60000 48 20 4 0 62) > "$T/can" 2>&1; rc=$?
last=$(tail -n 1 "$T/can"); vb=$(val "$last" vbad)
case "$last" in
    *" fail=0 "*) if [ $rc -eq 0 ] && [ "${vb:-0}" -gt 0 ]; then echo "v2_dx canary 62 caught (vbad=$vb, read whole, fail=0)"; else echo "v2_dx canary 62 NOT caught (rc=$rc: $last)"; fail=1; fi ;;
    *) echo "v2_dx canary 62 FAIL (rc=$rc: $last)"; fail=1 ;;
esac
[ $fail -eq 0 ] && echo "v2_dx PASS"
exit $fail

#!/bin/sh
# A forked reader's view advances reloading only the index chunks a merge
# rewrote (store/v2.tl v2_rd_load with TL_V2_RDCH, v2rc_*): the driver
# store/drivers/v2_rdch.tl fills a file datadir with OWNERS x SLOTS slots,
# then changes TOUCH random slots a block with a forked merge every K
# blocks, while a reader forked after the fill advances at each new
# generation and checks a digest of every slot it iterates against the
# node's for its view's newest block. Arms, per seed: TL_V2_RDCH=0 (every
# chunk read: the reference) and 1, both readers alike (exit 0, every check
# matched); with 1 the reader keeps some chunks and reads the others (kept
# and read both above 0, read below the chunks of the generations loaded);
# a reader that roots (every TT page loaded too); the node publishing each
# generation into a shared bank (v2sx_*: installed, nothing loaded) and
# every other one (the reader moves off a bank onto its own buffers: the
# bank's unchanged chunks copied); TL_V2_RDCH=2 (every kept chunk compared
# with its page, a mismatch counted: mis=, the reader's exit 5) with and
# without banks. Then the canary
# (v2_canary 7: each load keeps one changed slot-index chunk as it was)
# must be caught: a digest differs (reader exit 1) with TL_V2_RDCH=1, the
# page comparison counts it (exit 5) with 2. Every passing arm's node also
# adopts from the merger's delta (dx=) and never falls back (dxbad=0): a
# reader forked from the node, or copying a bank it published, keeps the
# node's chunk buffers, which the delta adoption must leave equal to their
# pages byte for byte (store/v2_merge.tl v2m_dx_ix).
# Prints "v2_rdch <arm>: <the reader's line>" per run.
# Usage: sh tests/store/v2_rdch.sh [SEEDS] [SLOTS]
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
SEEDS=${1:-2}
NS=${2:-40000}
T=${TMPDIR:-/tmp}/tl-store-v2rdch.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
"$TLC" build0 src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/ndb_ck_none.tl $S/v2_nrun.tl $S/v2_file.tl $S/v2_wal_file.tl $S/uring.tl $S/v2_file_batch.tl $S/drivers/v2_rdch.tl -o "$T/rc" >/dev/null || { echo "v2_rdch build FAILED"; exit 1; }
fail=0
val() { echo "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | tail -n 1; }
# arm: name, TL_V2_RDCH, seed, kind, canary, sx; sets OUT (the reader's
# line), NODE (the node's) and RC
arm() {
    rm -rf "$T/d"; mkdir -p "$T/d"
    out=$(cd "$T/d" && env TL_V2_RDCH=$2 "$T/rc" state.v2 $3 8 "$NS" 48 4 4 $4 $5 $6 2>&1); RC=$?
    OUT=$(echo "$out" | grep '^v2_rdch reader ' | tail -n 1)
    NODE=$(echo "$out" | grep '^v2_rdch adopts=' | tail -n 1)
    echo "v2_rdch $1 seed $3: ${OUT:-$(echo "$out" | tail -n 2 | tr '\n' ' ')} [$NODE]"
}
ok() { # the run passed: the node's line says reader=0 fail=0, and its
    # adoptions took the merger's delta (dx above 0) with none falling back
    # to the whole read (dxbad=0: with TL_V2_RDCH on the node seals the
    # chunks the delta rewrote and checks each checksum against the child's)
    case "$NODE" in *" reader=0 fail=0") [ $RC -eq 0 ] && [ "$(val "$NODE" dx)" -gt 0 ] && [ "$(val "$NODE" dxbad)" = 0 ] && return 0 ;; esac
    echo "v2_rdch FAIL $1 (rc=$RC): $NODE"; fail=1; return 1
}
s=1
while [ $s -le $SEEDS ]; do
    arm off 0 $s 0 0 0; ok "off seed $s" && { [ "$(val "$OUT" loads)" = 0 ] && [ "$(val "$OUT" checked)" -ge 2 ] || { echo "v2_rdch FAIL off seed $s: $OUT"; fail=1; }; }
    offrd=$(val "$OUT" advreads); offadv=$(val "$OUT" adv)
    arm on 1 $s 0 0 0
    if ok "on seed $s"; then
        ld=$(val "$OUT" loads); kp=$(val "$OUT" kept); rd=$(val "$OUT" read); ch=$(val "$OUT" chunks)
        [ "$ld" -ge 2 ] && [ "$kp" -gt 0 ] && [ "$rd" -gt 0 ] && [ "$rd" -lt "$ch" ] && [ "$(val "$OUT" checked)" -ge 2 ] || { echo "v2_rdch FAIL on seed $s: loads=$ld kept=$kp read=$rd chunks=$ch"; fail=1; }
        echo "v2_rdch seed $s pages read per advance (meta chain and chunks): off $offrd/$offadv, on $(val "$OUT" advreads)/$(val "$OUT" adv); chunks read $rd of $ch"
    fi
    arm roots 1 $s 1 0 0; ok "roots seed $s" && { [ "$(val "$OUT" kept)" -gt 0 ] || { echo "v2_rdch FAIL roots seed $s: nothing kept"; fail=1; }; }
    arm banks 1 $s 0 0 1; ok "banks seed $s" && { [ "$(val "$OUT" inst)" -ge 2 ] || { echo "v2_rdch FAIL banks seed $s: no bank installed"; fail=1; }; }
    arm half-banks 1 $s 0 0 2; ok "half-banks seed $s" && { [ "$(val "$OUT" inst)" -ge 1 ] && [ "$(val "$OUT" copied)" -gt 0 ] || { echo "v2_rdch FAIL half-banks seed $s: inst=$(val "$OUT" inst) copied=$(val "$OUT" copied)"; fail=1; }; }
    arm verify 2 $s 0 0 0; ok "verify seed $s"
    arm verify-half-banks 2 $s 0 0 2; ok "verify-half-banks seed $s"
    s=$((s + 1))
done
# the canary: one changed chunk kept as it was
arm canary 1 1 0 7 0
st=$(echo "$NODE" | sed -n 's/.* reader=\([0-9]*\).*/\1/p')
if [ "${st:-0}" = 1 ]; then echo "v2_rdch canary 7 caught (a digest differed)"; else echo "v2_rdch FAIL canary 7 not caught: $NODE"; fail=1; fi
arm canary-verify 2 1 0 7 0
st=$(echo "$NODE" | sed -n 's/.* reader=\([0-9]*\).*/\1/p')
if [ "${st:-0}" = 5 ]; then echo "v2_rdch canary 7 caught by the page comparison (exit 5)"; else echo "v2_rdch FAIL canary 7 not caught by the page comparison: $NODE"; fail=1; fi
[ $fail -eq 0 ] && echo "v2_rdch PASS"
exit $fail

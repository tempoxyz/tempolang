#!/bin/sh
# Crash-consistency DST of src-tl/store/kv.tl on the simulated disk.
# Usage: tests/store/kv_dst.sh [seeds [ops]]   (defaults 200 2000)
# TLC selects the stage0 compiler (default tests/store/tlc, the seed); KV the
# store under test (default src-tl/store/kv.tl). MIX overrides the crash
# mix "ckpt fsync partial rec" in percent (default "50 20 50 33"), ROT and
# MIS the corruption pass's bit-rot and misdirected-write chances (10 10),
# GAP the gaps passes' chance per crash of a detection-gap fault (50).
# JOBS (default nproc) splits each pass's seeds over that many processes;
# the results are the same as one process over all seeds. FIRST is the
# first seed (default 1; kv_soak.sh shards use offsets); CANARIES
# overrides the canary list ("none" runs none) and CSEEDS the canaries'
# seed count (default seeds).
#
# Passes (driver args: seeds ops mode first ckpt fsync rot mis partial rec
# gap gapmask strict pool):
#   classic   power loss with lost, applied, torn, garbage, reordered and
#             partial writes, crashes aimed into checkpoints, fsyncs and
#             recovery: violations=0 and every crash survived.
#   corrupt   the same plus bit-rot and misdirected writes: the store must
#             detect, not repair (report corruption or recover a correct
#             earlier state); a silently wrong state is a violation.
#             KV_DST_CORRUPT=warn reports its violations without failing.
#   gaps      the classic faults plus detection-gap faults aimed at
#             acknowledged state, of the kinds in KV_DST_GAPS_STRICT (a
#             mask: 1 stale once-valid page at its own address, 2 fallback
#             to the older superblock, 4 rot in the newest acknowledged
#             commit): the store must report corruption or recover exactly;
#             a silent rollback (undetected_gap) or wrong state fails.
#             Default mask: 3 when the store has canary 7 (gen-bound page
#             checksums and the superblock chain), 7 with canary 9 too
#             (damaged newest commit detected), else 0.
#   smallpool when the store evicts nodes (it has kv_n_evict): the corrupt
#             pass's faults with a node pool of SMALLPOOL (default 48),
#             so eviction, reloads and dirty-budget checkpoints run under
#             crashes, bit-rot and misdirected writes; gates like corrupt.
#   gaps_warn the remaining kinds (7 minus the strict mask), reported only.
#             KV_DST_GAPS=off skips both gaps passes.
#   canaries  1 commit without fsync, 2 replay despite a bad checksum,
#             3 superblock before snapshot fsync, 4 lying fsync, 5 freed
#             pages reused before the superblock is durable (classic
#             faults; canary 2 with every interrupted write leaving a
#             partial prefix); 6 no scan past the replay stop point and no
#             previous-commit check (bit-rot and misdirected writes); 7 no
#             page checksum verification, 8 superblock chain ignored, 9 a
#             commit damaged in every log copy treated as torn (bit-rot,
#             misdirection and detection-gap faults). Each runs when the
#             store has it and must report violations > 0. Canary 6 runs
#             here only in a store without canary 9: with it, a damaged
#             commit is reported (error 4) before the scan past the stop
#             point matters, and random faults practically never erase
#             both log copies of an acknowledged commit beyond recognition,
#             so they never reach canary 6's hole; kv_scen.sh scenarios 6
#             and 7 catch it deterministically instead.
# A store with canary 9 claims to detect media damage, so then a silent
# rollback (k < acked) is a violation in every pass (STRICT_RB=0|1
# overrides).
# Prints a fault table (power losses that exercised each fault class, and
# its events) summed over every pass and canary, one kv_dst pass=.. line
# per pass, then "kv_dst seeds=.. crashes=.. survived=.. violations=.."
# over the gating passes; exits non-zero on a violation in a gating pass
# or an uncaught canary.
set -eu
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
KV=${KV:-src-tl/store/kv.tl}
SEEDS=${1:-200}
OPS=${2:-2000}
MIX=${MIX:-50 20 50 33}
ROT=${ROT:-10}
MIS=${MIS:-10}
GAP=${GAP:-50}
FIRST=${FIRST:-1}
CSEEDS=${CSEEDS:-$SEEDS}
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 1)}
[ "$JOBS" -lt 1 ] && JOBS=1
set -- $MIX
CK=$1 FS=$2 PA=$3 RC=$4
OUT=${TMPDIR:-/tmp}/kv_dst.$$
# kv_verify() is the store's invariant check; a store without one gets a stub.
STUB=
grep -q '^fn kv_verify' "$KV" || STUB=src-tl/store/drivers/kv_verify_stub.tl
has() { grep -q "kv_canary [!=]= $1\b" "$KV"; }
DEF="1 2 3 4"
for c in 5 6 7 8 9; do has $c && DEF="$DEF $c"; done
has 9 && DEF=$(echo "$DEF" | sed 's/ 6\b//')
CANARIES=${CANARIES-$DEF}
[ "$CANARIES" = none ] && CANARIES=
STRICT=0
has 9 && STRICT=1
STRICT=${STRICT_RB:-$STRICT}
GMASK=0
has 7 && GMASK=3
has 7 && has 9 && GMASK=7
GMASK=${KV_DST_GAPS_STRICT:-$GMASK}
WMASK=$((7 & ~GMASK))
ALL=$OUT.all
"$TLC" build0 src-tl/rt.tl src-tl/store/kv_rng.tl src-tl/store/simdisk.tl \
    "$KV" $STUB src-tl/store/drivers/kv_dst.tl -o "$OUT" >/dev/null
: > "$ALL"
trap 'rm -f "$OUT" "$OUT".*' EXIT

# shard first count mode rot mis partial gap gapmask: one driver process,
# retried on a freshly written binary that is busy.
shard() {
    for try in 1 2 3 4 5; do
        if out=$("$OUT" "$2" "$OPS" "$3" "$1" "$CK" "$FS" "$4" "$5" "$6" "$RC" "$7" "$8" "$STRICT" $PL 2>&1); then
            printf '%s\n' "$out"
            return 0
        fi
        case "$out" in *"Text file busy"*) sleep 1 ;; *) printf '%s\n' "$out"; return 1 ;; esac
    done
    return 1
}

# run seeds mode rot mis partial gap gapmask: seeds FIRST.., over JOBS
# shards; prints the shards' violation and fault lines and one summed
# kv_dst line.
run() {
    ns=$1; shift
    jobs=$JOBS; [ "$jobs" -gt "$ns" ] && jobs=$ns
    per=$(( (ns + jobs - 1) / jobs ))
    j=0 first=$FIRST last=$((FIRST + ns - 1)) pids=
    while [ $first -le $last ]; do
        n=$per; [ $((first + n - 1)) -gt $last ] && n=$((last - first + 1))
        shard $first $n "$1" "$2" "$3" "$4" "$5" "$6" > "$OUT.s$j" &
        pids="$pids $!"
        first=$((first + n)) j=$((j + 1))
    done
    rc=0
    for p in $pids; do wait $p || rc=1; done
    i=0
    while [ $i -lt $j ]; do cat "$OUT.s$i"; rm -f "$OUT.s$i"; i=$((i + 1)); done > "$OUT.cat"
    [ $rc = 0 ] || { cat "$OUT.cat"; return 1; }
    grep -v '^kv_dst ' "$OUT.cat" || true
    awk '$1 == "kv_dst" { for (f = 2; f <= NF; f++) { split($f, a, "="); if (!(a[1] in v)) k[n++] = a[1]
             if (a[1] == "mode" || a[1] == "ops") v[a[1]] = a[2]; else v[a[1]] += a[2] } }
         END { printf "kv_dst"; for (i = 0; i < n; i++) printf " %s=%d", k[i], v[k[i]]; printf "\n" }' "$OUT.cat"
}

field() { printf '%s\n' "$1" | tail -n 1 | tr ' ' '\n' | sed -n "s/^$2=//p"; }

fail=0
tc=0 ts=0 tv=0
PL=
PASSES="classic corrupt"
grep -q '^var kv_n_evict' "$KV" && PASSES="$PASSES smallpool"
if [ "${KV_DST_GAPS:-on}" != off ]; then
    [ $GMASK != 0 ] && PASSES="$PASSES gaps"
    [ $WMASK != 0 ] && PASSES="$PASSES gaps_warn"
fi
for pass in $PASSES; do
    r=0 m=0 g=0 gm=7 mode=strict PL=
    case $pass in
        corrupt) r=$ROT m=$MIS; mode=${KV_DST_CORRUPT:-strict} ;;
        smallpool) r=$ROT m=$MIS PL=${SMALLPOOL:-48}; mode=${KV_DST_CORRUPT:-strict} ;;
        gaps) g=$GAP gm=$GMASK ;;
        gaps_warn) g=$GAP gm=$WMASK mode=warn ;;
    esac
    res=$(run "$SEEDS" 0 $r $m $PA $g $gm) || { echo "kv_dst $pass crashed"; printf '%s\n' "$res" | tail -n 3; exit 1; }
    printf '%s\n' "$res" >> "$ALL"
    printf '%s\n' "$res" | grep '^violation' | head -n 5 || true
    v=$(field "$res" violations); c=$(field "$res" crashes); s=$(field "$res" survived)
    printf '%s\n' "$res" | tail -n 1 | sed "s/^kv_dst mode=0/kv_dst pass=$pass gapmask=$gm/"
    if [ "$v" != 0 ] || [ "$c" != "$s" ] || [ "$c" = 0 ]; then
        if [ "$mode" = warn ]; then
            echo "WARN pass $pass: violations=$v crashes=$c survived=$s (reported only)"
        else
            echo "FAIL pass $pass: violations=$v crashes=$c survived=$s"; fail=1
        fi
    fi
    if [ "$mode" != warn ]; then
        tc=$((tc + c)) ts=$((ts + s)) tv=$((tv + v))
    fi
done
PL=
for m in $CANARIES; do
    # Canary 2 needs interrupted writes to leave parseable stale records.
    pa=$PA; [ $m = 2 ] && pa=100
    cr=0 cm=0 cg=0
    case $m in 6) cr=$ROT cm=$MIS ;; 7|8|9) cr=$ROT cm=$MIS cg=$GAP ;; esac
    res=$(run "$CSEEDS" $m $cr $cm $pa $cg 7) || { echo "kv_dst canary $m crashed"; fail=1; continue; }
    printf '%s\n' "$res" >> "$ALL"
    v=$(field "$res" violations)
    if [ "$v" != 0 ]; then
        echo "canary $m caught: violations=$v"
    else
        echo "FAIL canary $m not caught"; fail=1
    fi
done
awk '$1 == "fault_table" { split($2, a, "="); pl += a[2] }
     $1 == "fault" { split($3, a, "="); split($4, b, "="); if (!($2 in cw)) order[n++] = $2; cw[$2] += a[2]; ev[$2] += b[2] }
     END { printf "fault_table power_losses=%d\n", pl
           for (i = 0; i < n; i++) printf "fault %-13s crashes=%-7d events=%d\n", order[i], cw[order[i]], ev[order[i]] }' "$ALL"
echo "kv_dst seeds=$SEEDS first=$FIRST crashes=$tc survived=$ts violations=$tv gaps_strict=$GMASK strict_rollback=$STRICT"
[ $fail = 0 ] && echo "kv_dst ok"
exit $fail

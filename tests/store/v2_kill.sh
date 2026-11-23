#!/bin/sh
# Datadir v2's M2 path on a real file under SIGKILL (docs/DISK_NODE.md 5):
# store/drivers/v2_dst.tl's mode K built over store/v2_file.tl and
# v2_wal_file.tl finalizes blocks into state.v2 and wal.v2, printing
# "ack b" once each is acknowledged; it is killed at random times and
# restarted KILLS times. Each restart replays the WAL and must open at the
# last acknowledged block or the one after it, with every root, account,
# slot and code equal to the model rebuilt from blocks 1..B; then a last run
# finishes all BLOCKS and closes clean.
# Usage: sh tests/store/v2_kill.sh [KILLS] [BLOCKS] [SEED]
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
KILLS=${1:-20}
BLOCKS=${2:-3000}
SEED=${3:-5}
T=${TMPDIR:-/tmp}/tl-store-v2k.$$
mkdir -p "$T/d"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
"$TLC" build0 src-tl/rt.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/v2_file.tl $S/v2_wal_file.tl $S/drivers/v2_dst.tl -o "$T/v2k" >/dev/null || { echo "v2_kill build FAILED"; exit 1; }
fail=0
acked=0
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
            fi ;;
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
echo "v2_kill kills=$KILLS last_ack=$acked reopened=$got blocks=$BLOCKS"
[ $fail -eq 0 ] && echo "v2_kill PASS"
exit $fail

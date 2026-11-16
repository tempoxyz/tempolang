#!/bin/sh
# Real-process crash/restart DST of the full persistent state
# (src-tl/store/state_kv.tl over trie_db.tl and kv.tl on filedisk.tl,
# drivers/state_kill.tl). Per seed, on a fresh file: restarts times, a
# driver process opens the store, checks the recovered block k against
# the range the previous processes acknowledged (lo = the last "open" or
# "acked" line printed, hi = lo + 1 when that process was killed: the
# block in flight) and the model after k blocks (accounts, slots, code,
# the incremental root, the in-memory full root, and trie_db's root from
# scratch over the stored leaves, all equal to the model's root from
# scratch), then commits blocks of random state ops until it is killed
# with SIGKILL: on steps where seed + run is odd by the driver itself at
# a disk op drawn from (seed, run) (replayable: the violation line prints
# the driver's arguments), else by this script after a random 0.01..1 s.
# A last process with no kill checks the final state. Canaries (each must
# be caught): the driver acknowledging a block before state_commit, and
# state_kv's canaries 1-4 (split commit, zero slots kept, code lost,
# destroy not wiped). A canary's chains use self-kills only, so whether
# it is caught is a function of its seeds alone, not of where the
# runner's timing puts a timed kill: the split commit is caught only by a
# kill between its two kv commits, and with timed kills all three seeds
# missed it in 2 of 90 runs. A SIGKILL keeps the page cache: process crash, not
# power loss (state_crash.sh covers power loss on the simulated disk).
# Usage: sh tests/store/state_kill.sh [seeds [restarts]]   (defaults 4 6)
# FIRST the first seed (1), KILLOPS the self-kill range in disk ops
# (3000), CANARIES=off skips the canaries, STATE_KILL_DIR the directory
# for the store files (default $TMPDIR or /tmp). Prints a line per
# violation with its seed and run, then "state_kill seeds=.. crashes=..
# survived=.. self_kills=.. timed_kills=.. violations=.. blocks=..".
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
SEEDS=${1:-4}
RESTARTS=${2:-6}
FIRST=${FIRST:-1}
KILLOPS=${KILLOPS:-3000}
D=${STATE_KILL_DIR:-${TMPDIR:-/tmp}}/state_kill.$$
mkdir -p "$D"
trap 'rm -rf "$D"' EXIT
S=src-tl/store
BIN=$D/state_kill
"$TLC" build0 src-tl/rt.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/mpt_mem.tl \
    $S/state_root.tl $S/lines.tl $S/kv_rng.tl $S/filedisk.tl $S/kv.tl $S/tdb_kv.tl $S/trie_db.tl $S/state.tl \
    $S/state_kv.tl $S/drivers/state_kill.tl -o "$BIN" >/dev/null || { echo "state_kill build FAILED"; exit 1; }
BIG=1000000000

# chain seed canary stkv_canary: one seed's restarts and final check on a
# fresh $D/s.db; adds to crashes, survived, selfk, timedk, viol, blocks;
# prints each violation with the driver's arguments when verbose=1.
chain() {
    rm -f "$D/s.db"
    lo=0 hi=0 r=0 pending=0
    while [ $r -le "$RESTARTS" ]; do
        if [ $r -eq "$RESTARTS" ]; then
            blk=0 kill=0 mode=final
        elif [ "$2$3" != 00 ] || [ $(( ($1 + r) % 2 )) -eq 1 ]; then
            blk=$BIG kill=$KILLOPS mode=self
        else
            blk=$BIG kill=0 mode=timed
        fi
        args="$D/s.db $1 $r $lo $hi $blk $kill $2 $3"
        if [ $mode = timed ]; then
            # shellcheck disable=SC2086
            "$BIN" $args > "$D/o" 2>&1 &
            pid=$!
            rnd=$(od -An -N2 -tu2 /dev/urandom | tr -d ' ')
            sleep "$(awk -v r="$rnd" 'BEGIN { printf "%.3f", 0.01 + 0.99 * r / 65535 }')"
            kill -9 $pid 2>/dev/null
            wait $pid 2>/dev/null; rc=$?
        else
            # shellcheck disable=SC2086
            "$BIN" $args > "$D/o" 2>&1; rc=$?
        fi
        # pending: the crashes since the last open. A process can be
        # killed before its own open (a timed kill landing in its start,
        # recovery or model replay, which a loaded runner can stretch past
        # the 10 ms minimum; a self-kill inside recovery): its crash then
        # waits, with the one before it, for the next open to survive both.
        opened=$(grep -c '^open ' "$D/o")
        if [ "$opened" -gt 0 ]; then
            survived=$((survived + pending)); pending=0
        fi
        if [ $rc -eq 137 ]; then
            crashes=$((crashes + 1)); pending=$((pending + 1))
            [ $mode = self ] && selfk=$((selfk + 1))
            [ $mode = timed ] && timedk=$((timedk + 1))
        elif [ $rc -ne 0 ] || [ $mode != final ]; then
            viol=$((viol + 1))
            if [ "$verbose" = 1 ]; then
                echo "state_kill VIOLATION seed=$1 run=$r mode=$mode rc=$rc driver args: $args"
                grep -v '^acked ' "$D/o" | head -n 5 | sed 's/^/state_kill   /'
            fi
            return
        fi
        # Only whole lines count; killed before its open finished, the
        # range stands.
        last=$(grep -E '^(open|acked) [0-9]+$' "$D/o" | tail -n 1 | cut -d' ' -f2)
        if [ -n "$last" ]; then
            lo=$last hi=$last
            [ $rc -eq 137 ] && hi=$((last + 1))
        fi
        r=$((r + 1))
    done
    blocks=$((blocks + lo))
}

crashes=0 survived=0 selfk=0 timedk=0 viol=0 blocks=0 verbose=1
s=$FIRST
while [ $s -lt $((FIRST + SEEDS)) ]; do
    chain $s 0 0
    s=$((s + 1))
done
fail=0
[ $viol -eq 0 ] || fail=1
if [ $crashes -ne $survived ]; then
    echo "state_kill FAIL crashes=$crashes survived=$survived: a crash no later process recovered from"; fail=1
fi
echo "state_kill seeds=$SEEDS first=$FIRST restarts=$RESTARTS crashes=$crashes survived=$survived self_kills=$selfk timed_kills=$timedk violations=$viol blocks=$blocks"
if [ "${CANARIES:-on}" != off ]; then
    for c in "1 0" "0 1" "0 2" "0 3" "0 4"; do
        set -- $c
        crashes=0 survived=0 selfk=0 timedk=0 viol=0 blocks=0 verbose=0
        k=1
        while [ $k -le 3 ] && [ $viol -eq 0 ]; do
            chain $k $1 $2
            k=$((k + 1))
        done
        if [ $viol -eq 0 ]; then
            echo "state_kill FAIL canary ack=$1 stkv=$2 not caught"; fail=1
        else
            echo "state_kill canary ack=$1 stkv=$2 caught (seed $((k - 1)))"
        fi
    done
fi
[ $fail -eq 0 ] && echo "state_kill ok" || echo "state_kill FAILED"
exit $fail

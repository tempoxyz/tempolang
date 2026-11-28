#!/bin/sh
# The early build child (node/val_glue.tl vg_ex_send / vg_ex_try, session
# ExBase in node/propose.tl) under write-set faults: tests/node/tlnet's
# network (5 of a 7-validator localnet, slots 2..6, from genesis on
# loopback) with on each input "G *" (the five are tempolang peers: early
# seed partials and write sets on channel 6), "M <file>" (an empty mempool
# file, so each builds in its speculative build child) and "T TMS" (block
# cadence, default 250 ms), and slot 2 sending each write set with fault
# MODE (TL_EX=16 MODE + 1, vg_ex_fault), per mode in MODES (default
# "0 1 2 3 4 5"):
#   0  honest
#   1  one byte of the write set changed
#   2  the parent digest flipped
#   3  the block digest flipped
#   4  a length field one past the bytes
#   5  half the write set, its length field matching
# Each slot's RPC takes a 0x2 transfer from its own account every TICK
# seconds (default 0.3), so blocks carry transactions and are built by the
# build child whose write set goes to the next leader. In every mode the
# five must finalize FIN blocks (default 60) within WAIT seconds and agree
# on every digest, so a corrupt, truncated or misnamed write set changes
# neither safety nor liveness. The counts of write sets received and early
# children admitted and dropped are printed, not checked: on this
# network's small blocks few write sets go out (some runs none) and the
# verification ends before the cadence lets an early child fork (vg_ex_try
# reasons 6 then 3); the bench forks them under load, where ab.sh landed
# with ENV_B="TL_EX=17" (mode 1 on every validator) is the loaded check.
# usage: tests/node/tlnet/ex_fault.sh <tlc>   (from the repository root)
# env: BIN (a validator already built from this tree), MODES, FIN, WAIT,
#      PORT (RPC base port, default 18880), KEEP (copy logs there on
#      failure), TICK, TMS
set -eu
TLC=$1
D=$(pwd)/tests/node/tlnet
S=$(pwd)/src-tl
OUT=$(mktemp -d)
PIDS=""
stop() { for p in $PIDS; do kill $p 2> /dev/null || :; done; for p in $PIDS; do wait $p 2> /dev/null || :; done; PIDS=""; }
trap 'stop; rm -rf "$OUT"' EXIT
V=${BIN:-}
if [ -z "$V" ]; then V=$OUT/val; sh scripts/node-devnet/build-validator.sh "$TLC" "$V"; fi
for x in rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl \
  crypto/secp256k1_sign.tl drivers/tx_sign.tl; do cat "$S/$x"; printf '\n\034'; done | "$TLC" build0 > "$OUT/sign"
chmod +x "$OUT/sign"
. "$D/lock.sh"
tlnet_lock
B=${PORT:-18880}
W=${WAIT:-240}
FIN=${FIN:-60}
MODES=${MODES:-0 1 2 3 4 5}
gzip -dc $D/genesis.json.gz > "$OUT/genesis.json"
gzip -dc $D/node0.txt.gz > "$OUT/node0.txt"
SLOTS="2 3 4 5 6"
while read -r i k s; do echo "$k" > "$OUT/key$i"; echo "$s" > "$OUT/share$i"; done < $D/slots.txt
call() { curl -s -m 10 -X POST -H 'content-type: application/json' --data "$2" "http://127.0.0.1:$((B + $1))"; }
head_of() { x=$(call "$1" '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | jq -r '.result // "0x0"' 2> /dev/null || :); printf '%d' "${x:-0}" 2> /dev/null || echo 0; }
# field f of the last " early sent/in/fork/kept/bad/ok a/b/c/d/e/f" in stats file $1 (0: none)
ex_of() { x=$(grep -o 'early sent/in/fork/kept/bad/ok [0-9/]*' "$1" | tail -1 | awk '{ print $3 }' | cut -d/ -f"$2"); echo "${x:-0}"; }
# the localnet's funded keys (tests/node/tlnet/rpc.sh), one per slot 2..6
KEYS="ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d 5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a 7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6 47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a"
XF=a9059cbb00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c80000000000000000000000000000000000000000000000000000000000000001
# load: slot i's account sends nonce j, j + 1, ... to slot i's RPC
load() { j=0; while :; do k=2; for key in $KEYS; do raw=$(echo "E $key 1337 $j 1000000000 40000000000 300000 20c0000000000000000000000000000000000000 0 $XF" | "$OUT/sign"); call $k "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_sendRawTransaction\",\"params\":[\"$raw\"]}" > /dev/null 2>&1 || :; k=$((k + 1)); done; j=$((j + 1)); sleep "${TICK:-0.3}"; done; }
fail=0
check() { if [ "$2" = ok ]; then echo "$1: ok"; else echo "$1: FAIL ${3:-}"; fail=1; fi; }
for mode in $MODES; do
  R=$OUT/m$mode; mkdir -p "$R"
  for i in $SLOTS; do
    : > "$R/mp$i"
    { echo "H $((B + i))"; echo "G *"; echo "M $R/mp$i"; echo "T ${TMS:-250}"; cat "$OUT/node0.txt"; } > "$R/in$i"
    ex=1; [ "$i" = 2 ] && ex=$((16 * mode + 1))
    TL_EX=$ex "$V" "8${i}00" "$(cat "$OUT/key$i")" "$OUT/share$i" "$OUT/genesis.json" 1000 "$R/j$i" 2000 0 < "$R/in$i" >> "$R/o$i" 2>> "$R/e$i" &
    PIDS="$PIDS $!"
  done
  t=0; while [ "$(head_of 3)" -lt 2 ] && [ $t -lt "$W" ]; do sleep 1; t=$((t + 1)); done
  load & PIDS="$PIDS $!"
  while [ "$(head_of 3)" -lt "$FIN" ] && [ $t -lt "$W" ]; do sleep 1; t=$((t + 1)); done
  h=$(head_of 3)
  sleep 6
  stop
  [ "$h" -ge "$FIN" ] && r=ok || r=bad
  check "mode $mode: finalized height $h after ${t}s" $r
  bad=$(cat "$R"/o? | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n == "") next; if (n in d && d[n] != $3) bad++; d[n] = $3 } END { print bad + 0 }')
  [ "$bad" = 0 ] && r=ok || r=bad
  check "mode $mode: digests agree" $r "($bad heights)"
  nb=0; nk=0; ni=0
  for i in $SLOTS; do
    echo "  mode $mode slot $i early sent/in/fork/kept/bad/ok $(ex_of "$R/e$i" 1-6)" >&2
    [ "$i" = 2 ] && continue
    ni=$((ni + $(ex_of "$R/e$i" 2))); nb=$((nb + $(ex_of "$R/e$i" 5))); nk=$((nk + $(ex_of "$R/e$i" 6)))
  done
  echo "  mode $mode honest slots: write sets in $ni, early admitted $nk, dropped $nb" >&2
  [ $fail = 0 ] || [ -z "${KEEP:-}" ] || { mkdir -p "$KEEP/m$mode"; cp "$R"/o? "$R"/e? "$KEEP/m$mode"/ 2> /dev/null || :; }
done
[ $fail = 0 ] && echo "tlnet ex_fault: ok" || echo "tlnet ex_fault: FAIL"
exit $fail

#!/bin/bash
# tests/xe/exp.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK), on the
# lone xe validator's RPC on port $1 (TL_XE_SRC=1, cadence VAL_T):
#   1. right after a block, e1 (txgen's tip20 shape: an expiring nonce,
#      valid_before now + EXP_S) and h1 (the same shape, valid 270 s), both
#      admitted;
#   2. the next block holds h1;
#   3. its XP line drops e1 as expired (expd= 1 or more) and strikes
#      nothing (struck=0: an expired transaction is never executed or
#      retried);
#   4. e1 is in no block (no receipt).
# Each check prints "exp_send: ok ..." or "exp_send: FAIL ..." (the
# failures also in $2.hookerr).
# usage: exp_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]   env: VAL_T (15000), EXP_S (6: the RPC admits valid_before past the head's time + 3)
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}
VT=${VAL_T:-15000}; ES=${EXP_S:-6}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
: > "$PFX.hookerr"
ok() { echo "exp_send: ok   $*"; }
bad() { echo "exp_send: FAIL $*"; echo "exp_send: $*" >> "$PFX.hookerr"; }
rpc() { curl -s -m 10 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":$2}" "http://127.0.0.1:$PORT" 2> /dev/null || :; }
bn() { printf '%d\n' "$(rpc eth_blockNumber '[]' | jq -r '.result // "0x0"' 2> /dev/null || echo 0)" 2> /dev/null || echo 0; }
sign() { # sign <out> <now> <valid secs> <keys file>
  { echo "C 1337 40000000000 300000 $2 1 0 $3 0 0 0 0 0 0 $P1 $P0 0 0 1"; cat "$4"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$1"
  [ "$(wc -l < "$1")" = 1 ] || { bad "node_load signed $(wc -l < "$1") for $1"; exit 1; }
}
send() { rpc eth_sendRawTransaction "[\"$1\"]"; }
"$KEYS" 0 2 | awk '{ $4 = 1; print }' > "$PFX.k1"
"$KEYS" 2 2 | awk '{ $4 = 1; print }' > "$PFX.k2"
# 1. right after a block (so e1 waits about VAL_T for the next)
b0=$(bn); i=0
while [ "$(bn)" -le "$b0" ] && [ "$i" -lt $((VT / 100 * 3)) ]; do sleep 0.1; i=$((i + 1)); done
b1=$(bn); NOW=$(date +%s)
sign "$PFX.e1" "$NOW" "$ES" "$PFX.k1"
sign "$PFX.h1" "$NOW" 270 "$PFX.k2"
e1=$(cat "$PFX.e1"); h1=$(cat "$PFX.h1")
A=$(send "$e1"); E1=$(echo "$A" | jq -r '.result // empty' 2> /dev/null)
A2=$(send "$h1"); H1=$(echo "$A2" | jq -r '.result // empty' 2> /dev/null)
if [ -n "$E1" ] && [ -n "$H1" ]; then ok "e1 (valid $ES s) and h1 (valid 270 s) admitted at block $b1"; else bad "not admitted: e1 $A h1 $A2"; exit 1; fi
# 2. h1's receipt, in a block after b1
rc() { rpc eth_getTransactionReceipt "[\"$1\"]" | jq -r '.result.blockNumber // empty' 2> /dev/null; }
i=0; hb=
while [ -z "$hb" ] && [ "$i" -lt $((VT / 100 * 4 + 100)) ]; do
  [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null || break
  hb=$(rc "$H1"); [ -n "$hb" ] || { sleep 0.1; i=$((i + 1)); }
done
if [ -n "$hb" ]; then ok "h1 included in block $((hb))"; else bad "h1 not included"; exit 1; fi
# 3. that block's XP line (the validator's output)
xp=$(cat "$PFX.out" "$PFX.err" 2> /dev/null | grep -a "XP [0-9]* $((hb)) " | tail -n 1)
ex=$(echo "$xp" | sed -n 's/.* expd=\([0-9]*\).*/\1/p'); st=$(echo "$xp" | sed -n 's/.* struck=\([0-9]*\).*/\1/p')
if [ "${ex:-0}" -ge 1 ] && [ "${st:-x}" = 0 ]; then ok "block $((hb))'s XP: expd=$ex struck=$st"; else bad "block $((hb))'s XP: expd=${ex:-none} struck=${st:-none}: $xp"; fi
# 4. e1 never included
eb=$(rc "$E1")
if [ -z "$eb" ]; then ok "e1 (expired before its block) in no block"; else bad "e1 included in block $eb"; fi

#!/bin/bash
# tests/xe/gen.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): to the
# lone xe validator's RPC on port $1, NGEN general transactions (node_load
# kind 0: an EIP-1559 TIP-20 transfer on the protocol nonce, one from each
# of NGEN funded senders), each answer one line in $2.ans; then waits for
# their receipts (the count in $2.landed), giving up after GEN_STALL (90) s
# without a new one, and waits GEN_TAIL (4) s more so the validator's stats
# line shows the pool after the last block finalized.
# usage: gen_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]   env: NGEN (96)
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}; NGEN=${NGEN:-96}
STALL=${GEN_STALL:-90}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
: > "$PFX.hookerr"
err() { echo "gen_send: $*" >> "$PFX.hookerr"; echo "gen_send: $*" >&2; }
alive() { [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null; }
"$KEYS" 0 "$NGEN" | awk '{ $4 = 1; print }' > "$PFX.keys"
# C <chain> <max fee> <gas> <now> <count> <first> <valid secs> <w1559> <wproto> <w2d> <wfresh> <wexp> <wfee> <token> <fee token> <wkey> <wsponsor>
{ echo "C 1337 40000000000 300000 $(date +%s) $NGEN 0 3600 1 0 0 0 0 0 $P1 $P0 0 0"; cat "$PFX.keys"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$PFX.tx"
[ "$(wc -l < "$PFX.tx")" = "$NGEN" ] || { err "node_load signed $(wc -l < "$PFX.tx") of $NGEN"; exit 1; }
rpc() { curl -s -m 30 -X POST -H 'content-type: application/json' --data "$1" "http://127.0.0.1:$PORT" 2> /dev/null || :; }
: > "$PFX.ans"
i=0
while read -r t; do
  i=$((i + 1))
  a=$(rpc "{\"method\":\"eth_sendRawTransaction\",\"params\":[\"$t\"],\"id\":$i,\"jsonrpc\":\"2.0\"}")
  [ -n "$a" ] || { alive || { err "the validator exited before answering request $i"; exit 1; }; a='{"error":"no answer"}'; }
  echo "$a" >> "$PFX.ans"
done < "$PFX.tx"
grep -o '"result":"0x[0-9a-f]*"' "$PFX.ans" | cut -d'"' -f4 > "$PFX.hashes"
total=$(wc -l < "$PFX.hashes"); got=0; last=-1; tp=$(date +%s)
[ "$total" = "$NGEN" ] || err "$total of $NGEN admitted: $(grep -v '"result":"0x' "$PFX.ans" | head -n 2 | tr '\n' ' ')"
while :; do
  alive || { err "the validator exited while its transactions landed"; break; }
  got=0
  while read -r h; do
    case $(rpc "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getTransactionReceipt\",\"params\":[\"$h\"]}") in *'"blockNumber"'*) got=$((got + 1)) ;; esac
  done < "$PFX.hashes"
  [ "$got" -lt "$total" ] || break
  if [ "$got" -gt "$last" ]; then last=$got; tp=$(date +%s); fi
  if [ $(( $(date +%s) - tp )) -ge "$STALL" ]; then err "landing: $got of $total landed, none more in $STALL s"; break; fi
  sleep 1
done
echo "$got" > "$PFX.landed"
sleep "${GEN_TAIL:-4}"
echo "gen_send: $i sent, $total admitted, $got landed"
exit 0

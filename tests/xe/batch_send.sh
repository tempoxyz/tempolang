#!/bin/bash
# tests/xe/batch.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): to the
# lone validator's RPC on port $1, eth_sendRawTransaction calls in JSON-RPC
# batches (one array a request), each batch's answer one line in $2.ans:
#   1. batches of 1, 2 and 16 hot transfers (node_load kind 8);
#   2. a batch with one hot transaction twice: the second "already known";
#   3. a batch of hot ones around one from a sender the genesis does not
#      fund (refused for its balance on today's path: xe answers the hot
#      ones from their verdicts, the refused one as pl_admit does), and one
#      of two such alone;
#   4. a hot one with one whose valid_before passed;
#   5. hot ones around a general one (kind 0: not xe's shape, so the whole
#      batch takes today's path);
#   6. a batch of 64 hot ones, an empty batch and a single request;
# then waits for each admitted transaction's receipt (the count in
# $2.landed, the admitted in $2.nadm).
# usage: batch_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}
STALL=${BATCH_STALL:-180}; VB=${BATCH_VB:-270}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
NOW=$(date +%s); T0=$NOW
: > "$PFX.hookerr"
err() { echo "batch_send: $*" >> "$PFX.hookerr"; echo "batch_send: $*" >&2; }
alive() { [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null; }
sign() { # sign <out> <count> <the C line past the count> <keys file>
  { echo "C 1337 40000000000 300000 $NOW $2 $3"; cat "$4"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$1"
  [ "$(wc -l < "$1")" = "$2" ] || { err "node_load signed $(wc -l < "$1") of $2 for $1"; exit 1; }
}
"$KEYS" 0 200 | awk '{ $4 = 1; print }' > "$PFX.k1"
"$KEYS" 5000 10 > "$PFX.k2"
"$KEYS" 300 40 | awk '{ $4 = 1; print }' > "$PFX.k3"
sign "$PFX.th" 100 "0 $VB 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.k1"
sign "$PFX.tb" 3 "0 $VB 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.k2"
NOW=$((T0 - 600)); sign "$PFX.te" 1 "150 $VB 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.k1"; NOW=$T0
sign "$PFX.tg" 1 "1000 3600 1 0 0 0 0 0 $P1 $P0 0 0" "$PFX.k3"
: > "$PFX.ans"
id=0
# batch <tx>...: one request, each tx (h<n>, b<n>, e<n>, g<n>: line n of th,
# tb, te, tg) an element
batch() {
  local t f n body="[" sep=""
  for t in "$@"; do
    case $t in h*) f=th ;; b*) f=tb ;; e*) f=te ;; g*) f=tg ;; esac
    n=${t#?}; id=$((id + 1))
    body="$body$sep{\"jsonrpc\":\"2.0\",\"id\":$id,\"method\":\"eth_sendRawTransaction\",\"params\":[\"$(sed -n "${n}p" "$PFX.$f")\"]}"
    sep=","
  done
  post "$body]"
}
post() {
  local a
  a=$(printf '%s' "$1" | curl -s -m 60 -X POST -H 'content-type: application/json' --data-binary @- "http://127.0.0.1:$PORT" 2> /dev/null)
  [ -n "$a" ] || { err "request $id: no answer"; a='{"error":"no answer"}'; }
  echo "$a" | tr -d '\n' >> "$PFX.ans"; echo >> "$PFX.ans"
}
batch h1
batch h2 h3
batch $(seq 4 19 | sed 's/^/h/')
batch h20 h20 h21
batch h22 b1 h23
batch b2 b3
batch h24 e1
batch h25 g1 h26
batch $(seq 27 90 | sed 's/^/h/')
post '[]'
id=$((id + 1)); post "{\"jsonrpc\":\"2.0\",\"id\":$id,\"method\":\"eth_sendRawTransaction\",\"params\":[\"$(sed -n 91p "$PFX.th")\"]}"
# every admitted one's receipt
grep -o '"result":"0x[0-9a-f]\{64\}"' "$PFX.ans" | cut -d'"' -f4 > "$PFX.adm"
wc -l < "$PFX.adm" > "$PFX.nadm"
end=$(( $(date +%s) + STALL )); n=0
while [ "$(date +%s)" -lt $end ] && alive; do
  n=0
  for h in $(cat "$PFX.adm"); do
    r=$(curl -s -m 10 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getTransactionReceipt\",\"params\":[\"$h\"]}" "http://127.0.0.1:$PORT" 2> /dev/null | jq -r '.result.status // empty' 2> /dev/null)
    [ -z "$r" ] || n=$((n + 1))
  done
  [ "$n" -lt "$(cat "$PFX.nadm")" ] || break
  sleep 1
done
echo "$n" > "$PFX.landed"
exit 0

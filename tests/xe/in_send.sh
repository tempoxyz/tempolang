#!/bin/bash
# tests/xe/in.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): to the
# lone validator's RPC on port $1, eth_sendRawTransaction requests as curl
# sends them, each answer one line in $2.ans, in order:
#   1. N txgen tip20 transactions (drivers/node_load.tl kind 8: 0x76 on the
#      expiring nonce, one TIP-20 transfer, pathUSD fees) from the funded
#      senders: hot, admitted;
#   2. the first 10 each again right after it: "already known" (a repeat
#      whose original a block took meanwhile, checked by its receipt before
#      and after, is noted in $2.amb: its answer depends on that timing);
#   2b. NG general transactions from other funded senders (node_load kinds
#      0, 1, 2, 3, 5 and 7: an EIP-1559 TIP-20 transfer, 0x76 transfers on
#      the protocol nonce, on 2D nonce keys and on a fresh 2D key, one
#      paying its fee in pathUSD, one sponsored by a fee payer): not xe's
#      hot shape, so pl_admit admits them and xe's pipeline takes them from
#      the mempool as general records;
#   3. 5 from senders the genesis does not fund: refused for their balance;
#   4. 5 whose valid_before passed: refused;
#   5. 5 not valid yet (valid_after an hour ahead): refused;
#   6. once every admitted one landed, the first 5 again: refused as included;
# while a poller checks that every block eth_blockNumber reports is readable at
# once with a receipt for each of its transactions ($2.rpc: checks failures);
# then waits (60 s at most) for each admitted one's receipt, the count in $2.landed,
# and lists the validator's processes (pid ppid rss_kB name pss_kB) in $2.ps.
# usage: in_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]   env: N (40)
set -eu
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}; N=${N:-40}; NG=${NG:-30}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
NOW=$(date +%s)
sign() { # sign <now> <count> <first key> <keys file>
  { echo "C 1337 40000000000 300000 $1 $2 0 25 0 0 0 0 0 0 $P1 $P0 0 0 1"; cat "$4"; } | "$LOAD" | awk '$1 == "X" { print $4 }'
}
"$KEYS" 0 200 | awk '{ $4 = 1; print }' > "$PFX.k1"
"$KEYS" 5000 10 > "$PFX.k2"
"$KEYS" 300 40 | awk '{ $4 = 1; print }' > "$PFX.k3"
# the general mix: weights w1559 wproto w2d wfresh wexp wfee, token, fee token, wkey wsponsor
{ echo "C 1337 40000000000 300000 $NOW $NG 1000 3600 1 1 1 1 0 1 $P1 $P0 0 1"; cat "$PFX.k3"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$PFX.tx2"
sign "$NOW" "$N" 0 "$PFX.k1" > "$PFX.tx1"
sign "$NOW" 5 0 "$PFX.k2" > "$PFX.tx3"
sign $((NOW - 100)) 5 0 "$PFX.k1" > "$PFX.tx4"
{ echo "C 1337 40000000000 300000 $NOW 5 2000 25 0 0 0 0 0 0 $P1 $P0 0 0 1 $((NOW + 3600)) 0 0"; cat "$PFX.k1"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$PFX.tx5"
: > "$PFX.amb"
: > "$PFX.ans"
# meanwhile, the RPC's consistency while they arrive and land: each block
# eth_blockNumber reports readable at once (eth_getBlockByNumber not null),
# each of its transactions with a receipt; "<checks> <failures>" in
# $PFX.rpc, the failures in $PFX.rpcbad
rpc() { curl -s -m 10 -X POST -H 'content-type: application/json' --data "$1" "http://127.0.0.1:$PORT"; }
poll() {
  local c=0 b=0 bn blk h r
  : > "$PFX.rpcbad"
  while [ ! -e "$PFX.stop" ]; do
    bn=$(rpc '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | jq -r '.result // empty' 2> /dev/null || :)
    if [ -z "$bn" ]; then continue; fi
    blk=$(rpc "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"eth_getBlockByNumber\",\"params\":[\"$bn\",false]}")
    c=$((c + 1))
    if [ "$(echo "$blk" | jq -r '.result == null' 2> /dev/null || echo true)" = true ]; then
      b=$((b + 1)); echo "block $bn: null" >> "$PFX.rpcbad"
    else
      for h in $(echo "$blk" | jq -r '.result.transactions[]?'); do
        c=$((c + 1))
        r=$(rpc "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"eth_getTransactionReceipt\",\"params\":[\"$h\"]}")
        if [ "$(echo "$r" | jq -r '.result == null' 2> /dev/null || echo true)" = true ]; then
          b=$((b + 1)); echo "block $bn tx $h: no receipt" >> "$PFX.rpcbad"
        fi
      done
    fi
    echo "$c $b" > "$PFX.rpc"
  done
}
rm -f "$PFX.stop"
poll &
PP=$!
i=0
send() {
  i=$((i + 1))
  curl -s -m 30 -X POST -H 'content-type: application/json' --data "{\"method\":\"eth_sendRawTransaction\",\"params\":[\"$1\"],\"id\":$i,\"jsonrpc\":\"2.0\"}" "http://127.0.0.1:$PORT" >> "$PFX.ans"
  echo >> "$PFX.ans"
}
# 1 when transaction h has a receipt
landed() { case $(rpc "{"jsonrpc":"2.0","id":6,"method":"eth_getTransactionReceipt","params":["$1"]}") in *'"blockNumber"'*) echo 1 ;; *) echo 0 ;; esac; }
# the first 10 each sent twice in a row; a repeat whose original landed
# before or while it was sent is noted (its answer: included, not pending)
k=0
while read -r t; do
  send "$t"
  k=$((k + 1))
  if [ "$k" -le 10 ]; then
    h=$(tail -n 1 "$PFX.ans" | jq -r '.result // empty' 2> /dev/null || :)
    pre=0; [ -z "$h" ] || pre=$(landed "$h")
    send "$t"
    post=0; [ -z "$h" ] || post=$(landed "$h")
    [ "$pre$post" = 00 ] || echo "$i" >> "$PFX.amb"
  fi
done < "$PFX.tx1"
while read -r t; do send "$t"; done < "$PFX.tx2"
while read -r t; do send "$t"; done < "$PFX.tx3"
while read -r t; do send "$t"; done < "$PFX.tx4"
while read -r t; do send "$t"; done < "$PFX.tx5"
# then up to 60 s for every admitted transaction's receipt: how many landed in $PFX.landed
grep -o '"result":"0x[0-9a-f]*"' "$PFX.ans" | cut -d'"' -f4 > "$PFX.hashes"
end=$(( $(date +%s) + 60 ))
while :; do
  got=0
  while read -r h; do
    r=$(curl -s -m 10 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getTransactionReceipt\",\"params\":[\"$h\"]}" "http://127.0.0.1:$PORT")
    case $r in *'"blockNumber"'*) got=$((got + 1)) ;; esac
  done < "$PFX.hashes"
  [ "$got" -lt "$(wc -l < "$PFX.hashes")" ] && [ "$(date +%s)" -lt "$end" ] || break
  sleep 1
done
echo "$got" > "$PFX.landed"
# the first 5 again, now that they landed: refused as included in both runs
head -n 5 "$PFX.tx1" > "$PFX.tx6"
while read -r t; do send "$t"; done < "$PFX.tx6"
touch "$PFX.stop"
wait "$PP" || :
# the RPC keeps every block: each number from 1 to the head readable, and
# every transaction of the first block that holds some with a receipt
# ("<blocks> <missing blocks> <receipts> <missing receipts>" in $PFX.keep)
hd=$(rpc '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | jq -r '.result // "0x0"')
hn=$((hd)); mb=0; first=""
for b in $(seq 1 "$hn"); do
  blk=$(rpc "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"eth_getBlockByNumber\",\"params\":[\"$(printf '0x%x' "$b")\",false]}")
  if [ "$(echo "$blk" | jq -r '.result == null' 2> /dev/null || echo true)" = true ]; then mb=$((mb + 1)); echo "block $b: null" >> "$PFX.keepbad"; continue; fi
  if [ -z "$first" ] && [ "$(echo "$blk" | jq -r '.result.transactions | length')" -gt 0 ]; then first=$b; echo "$blk" | jq -r '.result.transactions[]' > "$PFX.first"; fi
done
nr=0; mr=0
if [ -n "$first" ]; then
  while read -r h; do
    nr=$((nr + 1))
    r=$(rpc "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"eth_getTransactionReceipt\",\"params\":[\"$h\"]}")
    if [ "$(echo "$r" | jq -r '.result == null' 2> /dev/null || echo true)" = true ]; then mr=$((mr + 1)); echo "block $first tx $h: no receipt" >> "$PFX.keepbad"; fi
  done < "$PFX.first"
fi
echo "$hn $mb $nr $mr" > "$PFX.keep"
# the validator's processes (its session: setsid), each one's RSS and PSS
# (kB, /proc/<pid>/smaps_rollup) and name, into $PFX.ps
if [ -n "${VPID:-}" ]; then
  for p in $(ps -o pid= --sid "$VPID" 2> /dev/null); do
    pss=$(awk '$1 == "Pss:" { print $2 }' "/proc/$p/smaps_rollup" 2> /dev/null || echo 0)
    echo "$p $(ps -o ppid=,rss=,comm= -p "$p" 2> /dev/null | awk '{ print $1, $2, $3 }') ${pss:-0}"
  done > "$PFX.ps"
fi
echo "in_send: $(wc -l < "$PFX.ans") answers, $got of $(wc -l < "$PFX.hashes") admitted landed"

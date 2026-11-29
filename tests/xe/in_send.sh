#!/bin/bash
# tests/xe/in.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): to the
# lone validator's RPC on port $1, eth_sendRawTransaction requests as curl
# sends them, each answer one line in $2.ans, in order:
#   1. N txgen tip20 transactions (drivers/node_load.tl kind 8: 0x76 on the
#      expiring nonce, one TIP-20 transfer, pathUSD fees) from the funded
#      senders: hot, admitted;
#   2. the first 10 each again right after it: "already known";
#   3. 5 from senders the genesis does not fund: refused for their balance;
#   4. 5 whose valid_before passed: refused;
# while a poller checks that every block eth_blockNumber reports is readable at
# once with a receipt for each of its transactions ($2.rpc: checks failures);
# then waits (60 s at most) for each admitted one's receipt, the count in $2.landed,
# and lists the validator's processes (pid ppid rss_kB name pss_kB) in $2.ps.
# usage: in_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]   env: N (40)
set -eu
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}; N=${N:-40}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
NOW=$(date +%s)
sign() { # sign <now> <count> <first key> <keys file>
  { echo "C 1337 40000000000 300000 $1 $2 0 25 0 0 0 0 0 0 $P1 $P0 0 0 1"; cat "$4"; } | "$LOAD" | awk '$1 == "X" { print $4 }'
}
"$KEYS" 0 200 | awk '{ $4 = 1; print }' > "$PFX.k1"
"$KEYS" 5000 10 > "$PFX.k2"
sign "$NOW" "$N" 0 "$PFX.k1" > "$PFX.tx1"
sign "$NOW" 5 0 "$PFX.k2" > "$PFX.tx3"
sign $((NOW - 100)) 5 0 "$PFX.k1" > "$PFX.tx4"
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
# the first 10 each sent twice in a row (the repeat while the first is surely pending)
k=0
while read -r t; do
  send "$t"
  k=$((k + 1))
  if [ "$k" -le 10 ]; then send "$t"; fi
done < "$PFX.tx1"
while read -r t; do send "$t"; done < "$PFX.tx3"
while read -r t; do send "$t"; done < "$PFX.tx4"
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
touch "$PFX.stop"
wait "$PP" || :
# the validator's processes (its session: setsid), each one's RSS and PSS
# (kB, /proc/<pid>/smaps_rollup) and name, into $PFX.ps
if [ -n "${VPID:-}" ]; then
  for p in $(ps -o pid= --sid "$VPID" 2> /dev/null); do
    pss=$(awk '$1 == "Pss:" { print $2 }' "/proc/$p/smaps_rollup" 2> /dev/null || echo 0)
    echo "$p $(ps -o ppid=,rss=,comm= -p "$p" 2> /dev/null | awk '{ print $1, $2, $3 }') ${pss:-0}"
  done > "$PFX.ps"
fi
echo "in_send: $(wc -l < "$PFX.ans") answers, $got of $(wc -l < "$PFX.hashes") admitted landed"

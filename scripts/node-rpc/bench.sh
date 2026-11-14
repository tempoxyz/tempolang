#!/bin/sh
# RPC latency under concurrent load, the tl follower against a tempo node on
# the same machine (both following the same chain): builds a request mix
# from the newest W blocks both nodes hold, then drives each node with
# drivers/rpc_bench.tl (C connections kept busy, N requests) and prints per
# method p50 / p99 / max in microseconds for both, mixed (every method in
# one shuffled stream) and alone (each method's requests by themselves).
# The mix, per tag:
#   blockNumber        eth_blockNumber
#   getBlockFull       eth_getBlockByNumber(n, true), every block of the window
#   receipt            eth_getTransactionReceipt, every tx
#   getLogs10/100/1000 eth_getLogs over 10, 100 and 1000 blocks ending in the window
#   getLogsAddr1000    the same 1000 blocks filtered by the newest 100 blocks'
#                      most frequent log address
#   ethCall            eth_call of each tx's {from, to, input} at latest
#   traceTx            debug_traceTransaction with callTracer
#   getProof           eth_getProof of each tx's to (slot 0) at latest
#   sendRaw            eth_sendRawTransaction of each tx's own bytes (already
#                      included: both answer an error after decoding,
#                      recovering and checking it)
# usage: scripts/node-rpc/bench.sh <rpc_bench binary> <tl port> <tempo port> <out dir>
# env: W (window, default 200 blocks), C (connections, default 32),
#      N (requests per run, default 20000), ALONE (1, the default: also each
#      method alone with N/4 requests), SEED (shuffle, default 1)
set -eu
RB=$1; TLP=$2; TP=$3; OUT=$4
W=${W:-200}; C=${C:-32}; N=${N:-20000}; ALONE=${ALONE:-1}; SEED=${SEED:-1}
mkdir -p "$OUT"
rpc() { curl -sf -H 'content-type: application/json' --data "$2" "http://127.0.0.1:$1"; }
bn() { rpc "$1" '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | jq -r .result; }
x() { printf 0x%x "$1"; }
h1=$(( $(bn "$TLP") )); h2=$(( $(bn "$TP") ))
H=$h1; [ "$h2" -lt "$H" ] && H=$h2
F=$(( H - W + 1 ))
echo "bench: blocks $F..$H (tl head $h1, tempo head $h2), C=$C N=$N" >&2
: > "$OUT/blocks.jsonl"
b=$F
while [ "$b" -le "$H" ]; do
  rpc "$TP" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getBlockByNumber\",\"params\":[\"$(x "$b")\",true]}" | jq -c .result >> "$OUT/blocks.jsonl"
  b=$((b + 1))
done
jq -r '.transactions[].hash' "$OUT/blocks.jsonl" | head -400 | while read -r t; do
  rpc "$TP" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"debug_getRawTransaction\",\"params\":[\"$t\"]}" | jq -r .result
done > "$OUT/raw.txt"
LA=$(rpc "$TP" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getLogs\",\"params\":[{\"fromBlock\":\"$(x $((H - 99)))\",\"toBlock\":\"$(x "$H")\"}]}" \
  | jq -r '[.result[].address] | group_by(.) | max_by(length) | .[0] // empty')
[ -n "$LA" ] || LA=0x20c0000000000000000000000000000000000000
{
  i=0; while [ $i -lt 50 ]; do echo 'blockNumber {"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}'; i=$((i + 1)); done
  jq -c '{jsonrpc: "2.0", id: 1, method: "eth_getBlockByNumber", params: [.number, true]}' "$OUT/blocks.jsonl" | sed 's/^/getBlockFull /'
  jq -c '.transactions[] | {jsonrpc: "2.0", id: 1, method: "eth_getTransactionReceipt", params: [.hash]}' "$OUT/blocks.jsonl" | head -400 | sed 's/^/receipt /'
  jq -c '.transactions[] | select(.to != null) | {jsonrpc: "2.0", id: 1, method: "eth_call", params: [{from: .from, to: .to, input: .input}, "latest"]}' "$OUT/blocks.jsonl" | head -400 | sed 's/^/ethCall /'
  jq -c '.transactions[] | {jsonrpc: "2.0", id: 1, method: "debug_traceTransaction", params: [.hash, {tracer: "callTracer"}]}' "$OUT/blocks.jsonl" | head -400 | sed 's/^/traceTx /'
  jq -c '.transactions[] | select(.to != null) | {jsonrpc: "2.0", id: 1, method: "eth_getProof", params: [.to, ["0x0"], "latest"]}' "$OUT/blocks.jsonl" | head -400 | sed 's/^/getProof /'
  jq -R -c 'select(startswith("0x")) | {jsonrpc: "2.0", id: 1, method: "eth_sendRawTransaction", params: [.]}' "$OUT/raw.txt" | sed 's/^/sendRaw /'
  for span in 10 100 1000; do
    k=0; while [ $k -lt 40 ]; do
      e=$(( H - (k * 7919) % W )); s=$(( e - span + 1 ))
      echo "getLogs$span {\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getLogs\",\"params\":[{\"fromBlock\":\"$(x $s)\",\"toBlock\":\"$(x $e)\"}]}"
      [ $span = 1000 ] && echo "getLogsAddr1000 {\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getLogs\",\"params\":[{\"fromBlock\":\"$(x $s)\",\"toBlock\":\"$(x $e)\",\"address\":\"$LA\"}]}"
      k=$((k + 1))
    done
  done
} > "$OUT/all.txt"
awk -v s="$SEED" 'BEGIN { srand(s) } { print rand() "\t" $0 }' "$OUT/all.txt" | sort -k1,1 | cut -f2- > "$OUT/mixed.txt"
echo "bench: $(wc -l < "$OUT/mixed.txt") requests:$(cut -d' ' -f1 "$OUT/all.txt" | sort | uniq -c | awk '{printf " %s=%s", $2, $1}')" >&2
run() { # <label> <file> <n>
  "$RB" "$TLP" "$C" "$3" < "$2" > "$OUT/$1.tl"
  "$RB" "$TP" "$C" "$3" < "$2" > "$OUT/$1.tempo"
  awk -v lab="$1" 'FNR == NR { if ($1 == "L") a[$2] = $0; if ($1 == "T") rt = $4; next }
    $1 == "L" && ($2 in a) { split(a[$2], t, " "); printf "%s %-16s n=%-6s err=%s/%s p50 %8s %8s  p99 %9s %9s  max %9s %9s %s\n",
      lab, $2, $3, t[4], $4, t[5], $5, t[7], $7, t[8], $8, (t[7] + 0 < $7 + 0) ? "tl" : "tempo" }
    $1 == "T" { r = $4 }
    END { printf "%s req/s tl %s tempo %s\n", lab, rt, r }' "$OUT/$1.tl" "$OUT/$1.tempo"
}
echo "# run tag n err(tl/tempo) p50(tl tempo) p99(tl tempo) max(tl tempo) p99-winner, microseconds"
run mixed "$OUT/mixed.txt" "$N"
if [ "$ALONE" = 1 ]; then
  for t in $(cut -d' ' -f1 "$OUT/all.txt" | sort -u); do
    grep "^$t " "$OUT/mixed.txt" > "$OUT/alone-$t.txt"
    run "alone-$t" "$OUT/alone-$t.txt" $(( N / 4 ))
  done
fi

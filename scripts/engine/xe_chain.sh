#!/bin/bash
# xe_chain.sh <rpc url> <out>: a node's chain over its JSON-RPC, block 0 to
# the head it reports, for a STATE_FILES=full validator to import
# (scripts/engine/xe_box.sh verify): <out> has "<n> <hash> <stateRoot>
# <receiptsRoot> <txs>" per height, <out>.br the node input's B and R lines
# (the block's number and hash, then its raw bytes: debug_getRawBlock), as
# tests/node/pipe_devnet/run.sh's chain() writes them. BATCH (4) blocks a
# request: a block of 30,000 transactions is ~10 MB of hex. XE_CHAIN_RAW=0:
# <out> only (no raw blocks, no <out>.br), for a check of the chain's hashes
# and transaction counts (xe_box.sh run: verify replays the block store).
# XE_CHAIN_HOLES=1 (with XE_CHAIN_RAW=0): a block the node no longer answers
# (its RPC ring, RSL_CAP transactions, dropped it) has no line rather than
# failing, but the head must answer: scripts/engine/xe_chain_store.py fills
# the holes from the node's block store (load.sh LOAD_STORE). XE_CHAIN_LAST=N:
# blocks 0..N rather than to the head (load.sh reads block 0 at the node's
# start, before its ring can drop it).
set -u
url=$1; out=$2; B=${BATCH:-4}; RAW=${XE_CHAIN_RAW:-1}; HOLES=${XE_CHAIN_HOLES:-0}
[ "$RAW" = 0 ] || HOLES=0
rpc() { curl -s -m 300 -X POST -H 'content-type: application/json' --data-binary @- "$url"; }
last=${XE_CHAIN_LAST:-$(echo '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | rpc | jq -r '.result // empty')}
[ -n "$last" ] || { echo "xe_chain: no eth_blockNumber from $url" >&2; exit 1; }
last=$((last))
: > "$out"; [ "$RAW" = 0 ] || : > "$out.br"
a=0
while [ $a -le "$last" ]; do
  b=$((a + B - 1)); [ $b -le "$last" ] || b=$last
  seq $a $b | awk '{ printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getBlockByNumber\",\"params\":[\"0x%x\",false]}", (NR > 1 ? "," : "["), $1, $1 } END { print "]" }' |
    rpc | jq -r 'sort_by(.id)[] | if .result then "\(.id) \(.result.hash) \(.result.stateRoot) \(.result.receiptsRoot) \(.result.transactions | length)" else "\(.id) missing" end' > "$out.h" || { echo "xe_chain: blocks $a..$b: no answer" >&2; exit 1; }
  : > "$out.r"
  if [ "$RAW" != 0 ]; then
    seq $a $b | awk '{ printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"debug_getRawBlock\",\"params\":[\"0x%x\"]}", (NR > 1 ? "," : "["), $1, $1 } END { print "]" }' |
      rpc | jq -r 'sort_by(.id)[] | "\(.id) \(.result // "missing")"' > "$out.r" || { echo "xe_chain: raw blocks $a..$b: no answer" >&2; exit 1; }
  fi
  if [ "$HOLES" = 1 ]; then
    grep -v ' missing$' "$out.h" > "$out.k"; mv "$out.k" "$out.h"
    [ $b -lt "$last" ] || grep -q "^$last " "$out.h" || { echo "xe_chain: head block $last: answer missing" >&2; exit 1; }
  elif grep -q missing "$out.h" "$out.r"; then echo "xe_chain: blocks $a..$b: $(cat "$out.h" "$out.r" | grep -c missing) answers missing" >&2; exit 1; fi
  cat "$out.h" >> "$out"
  [ "$RAW" = 0 ] || awk 'NR == FNR { h[$1] = $2; next } { print "B", $1, h[$1], 0; print "R", $2 }' "$out.h" "$out.r" >> "$out.br"
  a=$((b + 1))
done
rm -f "$out.h" "$out.r"
miss=; [ "$HOLES" = 0 ] || miss=", $(( last + 1 - $(wc -l < "$out") )) the node no longer answers"
echo "xe_chain: blocks 0..$last ($(awk '{ s += $5 } END { print s + 0 }' "$out") transactions$miss) from $url"

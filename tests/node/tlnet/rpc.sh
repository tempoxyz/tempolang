#!/bin/sh
# Raw transactions sent over JSON-RPC to tempolang validators land in the
# blocks they propose, live: tests/node/tlnet's network (5 of a 7-validator
# localnet, slots 2..6, from genesis on loopback, every validator the
# full-state tl validator of scripts/node-devnet/build-validator.sh) with
# "H <port>" on each validator's input, so each serves the follower's
# JSON-RPC (node/val_rpc.tl) on 127.0.0.1:PORT+slot. cast signs each
# transaction against a validator's RPC (chain id, nonces) and sends it
# there; there is no transaction gossip, so a transaction can only be
# included by the validator it was sent to, when it proposes.
#   slot 2: 0x2, legacy and 0x1 transfers on one account nonce, the last two
#           sent in reverse order (queued on a nonce gap, then promoted);
#   slot 4: 0x76 with a fee token, 0x76 on a 2D nonce key;
#   slot 6: 0x76 with an expiring nonce; then a replacement of a queued
#           transaction (the higher-priced one must be the one included).
# Every accepted transaction must get a receipt with status 1 from another
# validator's RPC (slot 3, which never saw it), in a block whose proposer
# (its "P <view> <number> <digest> t=<txs>" line) is the slot it was sent
# to, and all five must agree on every finalized digest.
# usage: tests/node/tlnet/rpc.sh <tlc>   (from the repository root; needs cast, curl, jq)
# env: BIN (a validator already built from this tree), PORT (RPC base port,
#      default 18780), KEEP (copy logs there on failure), WAIT (seconds per
#      receipt, default 180)
#      (the consensus ports are the localnet's 8200..8600: one run per host)
set -eu
TLC=$1
D=$(pwd)/tests/node/tlnet
OUT=$(mktemp -d)
PIDS=""
trap 'for p in $PIDS; do kill $p 2> /dev/null || :; done; rm -rf "$OUT"' EXIT
V=${BIN:-}
if [ -z "$V" ]; then V=$OUT/val; sh scripts/node-devnet/build-validator.sh "$TLC" "$V"; fi
B=${PORT:-18780}
W=${WAIT:-180}
gzip -dc $D/genesis.json.gz > "$OUT/genesis.json"
gzip -dc $D/node0.txt.gz > "$OUT/node0.txt"
SLOTS="2 3 4 5 6"
while read -r i k s; do echo "$k" > "$OUT/key$i"; echo "$s" > "$OUT/share$i"; done < $D/slots.txt
for i in $SLOTS; do
  { echo "H $((B + i))"; cat "$OUT/node0.txt"; } > "$OUT/in$i"
  "$V" "8${i}00" "$(cat "$OUT/key$i")" "$OUT/share$i" "$OUT/genesis.json" 1000 "$OUT/j$i" 2000 0 < "$OUT/in$i" >> "$OUT/o$i" 2>> "$OUT/e$i" &
  PIDS="$PIDS $!"
done
rpc() { echo "http://127.0.0.1:$((B + $1))"; }
call() { curl -s -m 10 -X POST -H 'content-type: application/json' --data "$2" "$(rpc "$1")"; }
fail=0
check() { if [ "$2" = ok ]; then echo "$1: ok"; else echo "$1: FAIL $3"; fail=1; fi; }
nrpc=0; for i in $SLOTS; do grep -q "^node: rpc $((B + i)) ok" "$OUT/o$i" 2> /dev/null && nrpc=$((nrpc + 1)); done
t=0; while [ "$(printf '%d' "$(call 3 '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | jq -r '.result // "0x0"' 2> /dev/null || echo 0)")" -lt 3 ] && [ $t -lt 240 ]; do sleep 1; t=$((t + 1)); done
nrpc=0; for i in $SLOTS; do grep -q "^node: rpc $((B + i)) ok" "$OUT/o$i" && nrpc=$((nrpc + 1)); done
h=$(printf '%d' "$(call 3 '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | jq -r .result)")
[ "$nrpc" = 5 ] && [ "$h" -ge 3 ] && r=ok || r=bad
check "5 validators serve RPC, finalized height $h after ${t}s" $r
K0=ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
K1=59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d
K2=5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a
K3=7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6
A1=0x70997970c51812dc3a010c7d01b50e0d17dc79c8
A3=0x90f79bf6eb2c4f870365e785982e1f101e93b906
P=0x20c0000000000000000000000000000000000000
T1=0x20c0000000000000000000000000000000000001
D1=$(cast calldata 'transfer(address,uint256)' $A1 1)
D3=$(cast calldata 'transfer(address,uint256)' $A3 7)
F="--gas-price 40gwei --priority-gas-price 1gwei"
G="--gas-limit 300000"
mk() { s=$1; shift; cast mktx --rpc-url "$(rpc "$s")" --chain 1337 "$@"; }
: > "$OUT/sent"
# send SLOT LABEL RAW: eth_sendRawTransaction to SLOT; records "<slot> <hash> <label>" when accepted
send() {
  a=$(call "$1" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_sendRawTransaction\",\"params\":[\"$3\"]}")
  hh=$(printf '%s' "$a" | jq -r '.result // empty')
  if [ -n "$hh" ]; then echo "$1 $hh $2" >> "$OUT/sent"; echo "sent $2 to slot $1: $hh"; else echo "sent $2 to slot $1: refused $(printf '%s' "$a" | jq -c .error)"; fi
}
send 2 "0x2 nonce 0" "$(mk 2 --private-key $K0 --nonce 0 $G $F $P $D1)"
send 2 "legacy nonce 2 (gap)" "$(mk 2 --private-key $K0 --nonce 2 $G --legacy --gas-price 40gwei $P $D3)"
send 2 "0x1 nonce 1 (fills it)" "$(mk 2 --private-key $K0 --nonce 1 $G --gas-price 40gwei --access-list '[]' --legacy $P $D1)"
send 4 "0x76 fee token" "$(mk 4 --private-key $K1 --nonce 0 $G $F --tempo.fee-token $T1 $P $D1)"
send 4 "0x76 2D nonce key" "$(mk 4 --private-key $K1 --nonce 0 $G $F --tempo.nonce-key 7 $P $D3)"
send 6 "0x76 expiring nonce" "$(mk 6 --private-key $K2 --tempo.expires 25 $G $F $P $D1)"
# a queued transaction replaced: only the replacement may land
send 6 "0x2 K3 nonce 1 (gap)" "$(mk 6 --private-key $K3 --nonce 1 $G $F $P $D1)"
REPL=$(mk 6 --private-key $K3 --nonce 1 $G --gas-price 50gwei --priority-gas-price 2gwei $P $D3)
send 6 "0x2 K3 nonce 1 replacement" "$REPL"
send 6 "0x2 K3 nonce 0 (fills it)" "$(mk 6 --private-key $K3 --nonce 0 $G $F $P $D1)"
OLD=$(awk '/K3 nonce 1 \(gap\)/ {print $2}' "$OUT/sent")
pool=$(call 6 '{"jsonrpc":"2.0","id":1,"method":"txpool_status","params":[]}' | jq -c .result)
echo "slot 6 txpool_status after the sends: $pool"
nsent=$(wc -l < "$OUT/sent")
[ "$nsent" = 9 ] && r=ok || r=bad
check "9 of 9 accepted by eth_sendRawTransaction" $r "($nsent)"
# receipts from slot 3
ok=0; prop=0
while read -r s hh label; do
  [ "$hh" = "$OLD" ] && continue
  t=0; rc=null
  while [ $t -lt "$W" ]; do
    rc=$(call 3 "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getTransactionReceipt\",\"params\":[\"$hh\"]}" | jq -c '.result // null')
    [ "$rc" != null ] && break
    sleep 1; t=$((t + 1))
  done
  st=$(printf '%s' "$rc" | jq -r '.status // "none"'); bn=$(printf '%d' "$(printf '%s' "$rc" | jq -r '.blockNumber // "0x0"')")
  pl=$(awk -v n="$bn" '$1 == "P" && $3 == n && $5 ~ /^t=/' "$OUT/o$s" | head -n 1)
  echo "$label (slot $s): status $st block $bn  proposer line: ${pl:-none}"
  [ "$st" = 0x1 ] && ok=$((ok + 1))
  [ -n "$pl" ] && prop=$((prop + 1))
done < "$OUT/sent"
[ $ok = 8 ] && r=ok || r=bad
check "8 receipts with status 1 on another validator" $r "($ok)"
[ $prop = 8 ] && r=ok || r=bad
check "each in a block proposed by the validator it was sent to" $r "($prop)"
oldrc=$(call 3 "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getTransactionReceipt\",\"params\":[\"$OLD\"]}" | jq -c .result)
[ "$oldrc" = null ] && r=ok || r=bad
check "the replaced transaction was never included" $r "($oldrc)"
pool=$(call 6 '{"jsonrpc":"2.0","id":1,"method":"txpool_status","params":[]}' | jq -c .result)
[ "$pool" = '{"pending":"0x0","queued":"0x0"}' ] && r=ok || r=bad
check "slot 6's pool empty after inclusion" $r "($pool)"
bad=$(cat "$OUT"/o? | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n == "") next; if (n in d && d[n] != $3) bad++; d[n] = $3 } END { print bad + 0 }')
[ "$bad" = 0 ] && r=ok || r=bad
check "digests agree" $r "($bad heights)"
for i in $SLOTS; do echo "slot $i: $(grep -c '^P .* t=' "$OUT/o$i") proposals with txs, $(grep -c '^P ' "$OUT/o$i") proposals, finalized $(awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/ && substr($i, 3) + 0 > m) m = substr($i, 3) + 0 } END { print m + 0 }' "$OUT/o$i")" >&2; done
[ $fail = 0 ] && echo "tlnet rpc: ok" || { echo "tlnet rpc: FAIL"; [ -z "${KEEP:-}" ] || { mkdir -p "$KEEP"; cp "$OUT"/o? "$OUT"/e? "$OUT/sent" "$KEEP"/ 2> /dev/null || :; }; }
exit $fail

#!/bin/bash
# tests/xe/fin.sh's evict arm (tests/node/pipe_devnet/run.sh LONE_HOOK): the
# finalize stage (src-tl/xe/xe_fin.tl xfs_*, TL_XE_FIN_W=1) on a store far
# smaller than a run (fin.sh: the H line's ring bytes, VAL_RING, and
# TL_XE_FIN_LCAP's summary ring), so the filer evicts records and
# summaries all along while tests/xe/evict_read.py reads the oldest blocks
# the lone validator's RPC (port $1) holds as they go, over one keep-alive
# connection: each answer whole or null, never two records mixed (a block,
# its receipts and its transaction count in one batch; the block by hash
# and its transactions and receipts by hash), and every block
# eth_blockNumber reports readable with its receipts. Meanwhile ROUNDS
# rounds of PER txgen tip20 transfers go in (in_send.sh's kind 8), a pause
# after each. Results in $2.ev: "<checks> <torn> <nulls> <head checks>
# <head failures> <landed> <of>" (the last round's), the torn and failed
# answers in $2.evbad; then "<checks> <lean> <gone>" in $2.evend: block 1's
# receipts gone (its record evicted: gone 1), its summary held (lean 1) or
# not.
# usage: evict_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]   env: ROUNDS (12), PER (40)
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}; ROUNDS=${ROUNDS:-12}; PER=${PER:-40}
VB=${IN_VB:-270}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
NOW=$(date +%s)
: > "$PFX.hookerr"
err() { echo "evict_send: $*" >> "$PFX.hookerr"; echo "evict_send: $*" >&2; }
PP=
cleanup() { touch "$PFX.stop"; [ -z "$PP" ] || kill "$PP" 2> /dev/null; }
trap cleanup EXIT
trap 'err "terminated"; exit 1' INT TERM HUP
alive() { [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null; }
rpc() { curl -s -m 30 -X POST -H 'content-type: application/json' --data "$1" "http://127.0.0.1:$PORT" 2> /dev/null || :; }
q() { rpc "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":[$2]}"; }
isnull() { [ -z "$1" ] || [ "$(echo "$1" | jq -r '.result == null' 2> /dev/null)" != false ]; }
"$KEYS" 0 200 | awk '{ $4 = 1; print }' > "$PFX.k1"
{ echo "C 1337 40000000000 300000 $NOW $((ROUNDS * PER)) 0 $VB 0 0 0 0 0 0 $P1 $P0 0 0 1"; cat "$PFX.k1"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$PFX.etx"
[ "$(wc -l < "$PFX.etx")" = $((ROUNDS * PER)) ] || { err "node_load signed $(wc -l < "$PFX.etx") of $((ROUNDS * PER))"; exit 1; }
: > "$PFX.evbad"
rm -f "$PFX.stop"
echo "0 0 0 0 0" > "$PFX.evr"
python3 -I "$(dirname "$0")/evict_read.py" "$PORT" "$PFX" "$PFX.stop" &
PP=$!
i=0
: > "$PFX.ehash"
while read -r x; do
  i=$((i + 1))
  a=$(curl -s -m 60 -X POST -H 'content-type: application/json' --data "{\"method\":\"eth_sendRawTransaction\",\"params\":[\"$x\"],\"id\":$i,\"jsonrpc\":\"2.0\"}" "http://127.0.0.1:$PORT" 2> /dev/null)
  echo "$a" | grep -o '"result":"0x[0-9a-f]*"' | cut -d'"' -f4 >> "$PFX.ehash"
  [ $((i % PER)) != 0 ] || sleep 2
  alive || { err "the validator (pid $VPID) exited while sending"; exit 1; }
done < "$PFX.etx"
# the last round landed, and the reader through a few more laps
sleep 20
got=0
while read -r x; do
  case $(q eth_getTransactionReceipt "\"$x\"") in *'"blockNumber"'*) got=$((got + 1)) ;; esac
done < <(tail -n "$PER" "$PFX.ehash")
touch "$PFX.stop"
wait "$PP" 2> /dev/null; PP=
alive || { err "the validator (pid $VPID) exited"; exit 1; }
read -r c t z hc hb < "$PFX.evr"
echo "$c $t $z $hc $hb $got $PER" > "$PFX.ev"
gone=0; isnull "$(q eth_getBlockReceipts '"0x1"')" && gone=1
lean=0; isnull "$(q eth_getBlockByNumber '"0x1",false')" || lean=1
echo "$c $lean $gone" > "$PFX.evend"
echo "evict_send: $c checks, $t torn, $z null, head $hc checks $hb failed, last round $got of $PER landed; block 1's record evicted $gone, its summary held $lean"
exit 0

#!/bin/bash
# tests/xe/hold.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): the
# RPC hold under xe's intake, on the lone validator's RPC on port $1, run
# with TL_RPC_HOLD=1 and a long cadence (VAL_T), so one general transaction
# waiting for a block holds the RPC (node/val_rpc.tl vr_hold_tick; each
# change of the hold logged by TL_HOLD_LOG=1 as an "RH" line on the
# validator's stderr, $2.err):
#   1. right after a block, g1 (an EIP-1559 TIP-20 transfer: not xe's hot
#      shape, so today's path, pl_admit and the mempool): admitted, and the
#      hold engages (an RH line "hw/hb 1/");
#   2. while it holds, g2 (general): refused "txpool is full" (-32003) at
#      once, well within TL_RPC_HOLD_MS (HOLD_MS), never held (xe's intake
#      refuses at once, as admission refuses its own hot shape at once when
#      its pool is full; a held transaction's valid_before can pass in the
#      hold);
#   3. while it holds, h1 (xe's hot shape, txgen's tip20): admitted at once;
#   4. once g1's block landed, the hold released (an RH line "hw/hb 0/0")
#      and g3 (general) admitted at once.
# Each check prints "hold_send: ok ..." or "hold_send: FAIL ..." (the
# failures also in $2.hookerr).
# usage: hold_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]   env: HOLD_MS (15000), VAL_T (20000)
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}
MS=${HOLD_MS:-15000}; VT=${VAL_T:-20000}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
NOW=$(date +%s)
: > "$PFX.hookerr"
ok() { echo "hold_send: ok   $*"; }
bad() { echo "hold_send: FAIL $*"; echo "hold_send: $*" >> "$PFX.hookerr"; }
sign() { # sign <out> <count> <the C line past the count> <keys file>
  { echo "C 1337 40000000000 300000 $NOW $2 $3"; cat "$4"; } | "$LOAD" | awk '$1 == "X" { print $4 }' > "$1"
  [ "$(wc -l < "$1")" = "$2" ] || { bad "node_load signed $(wc -l < "$1") of $2 for $1"; exit 1; }
}
"$KEYS" 0 200 | awk '{ $4 = 1; print }' > "$PFX.k1"
"$KEYS" 300 40 | awk '{ $4 = 1; print }' > "$PFX.k3"
sign "$PFX.hot" 1 "0 270 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.k1"
sign "$PFX.gen" 3 "1000 3600 1 0 0 0 0 0 $P1 $P0 0 0" "$PFX.k3"
ms() { echo $(( $(date +%s%N) / 1000000 )); }
# send <raw>: the answer in A, its time in DT (ms)
send() {
  local t0; t0=$(ms)
  A=$(curl -s -m $((MS / 1000 * 3 + 30)) -X POST -H 'content-type: application/json' --data "{\"method\":\"eth_sendRawTransaction\",\"params\":[\"$1\"],\"id\":1,\"jsonrpc\":\"2.0\"}" "http://127.0.0.1:$PORT" 2> /dev/null || :)
  DT=$(( $(ms) - t0 ))
}
bn() { printf '%d\n' "$(curl -s -m 10 -X POST -H 'content-type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' "http://127.0.0.1:$PORT" 2> /dev/null | jq -r '.result // "0x0"' 2> /dev/null || echo 0)" 2> /dev/null || echo 0; }
lastrh() { grep -a 'node: RH hw/hb' "$PFX.err" 2> /dev/null | tail -n 1; }
# rh <want> <s>: 0 once the last RH line shows hw/hb <want>, within s seconds
rh() {
  local i=0
  while [ "$i" -lt $(($2 * 10)) ]; do
    lastrh | grep -q "hw/hb $1" && return 0
    [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null || return 1
    sleep 0.1; i=$((i + 1))
  done
  return 1
}
g1=$(sed -n 1p "$PFX.gen"); g2=$(sed -n 2p "$PFX.gen"); g3=$(sed -n 3p "$PFX.gen"); h1=$(sed -n 1p "$PFX.hot")
# 1. a fresh cadence window: right after a block
b0=$(bn); i=0
while [ "$(bn)" -le "$b0" ] && [ "$i" -lt $((VT / 100 * 3)) ]; do sleep 0.1; i=$((i + 1)); done
send "$g1"
case $A in *'"result":"0x'*) ok "g1 (general) admitted" ;; *) bad "g1 (general) not admitted: $A"; exit 1 ;; esac
if rh '1/' 5; then ok "the hold engaged with g1 waiting (TL_RPC_HOLD=1): $(lastrh)"; else bad "the hold did not engage: $(lastrh)"; exit 1; fi
# 2. a general send while it holds
send "$g2"
case $A in *'"code":-32003'*'txpool is full'*)
  if [ "$DT" -lt 3000 ]; then ok "g2 (general) while the hold is on: txpool is full in $DT ms (TL_RPC_HOLD_MS $MS)"
  else bad "g2 (general) while the hold is on: txpool is full after $DT ms, held (TL_RPC_HOLD_MS $MS; want at once)"; fi ;;
*) bad "g2 (general) while the hold is on: answered after $DT ms: $A (want txpool is full at once)" ;;
esac
# 3. a hot send while it holds
if lastrh | grep -q 'hw/hb 1/'; then
  send "$h1"
  case $A in *'"result":"0x'*) if [ "$DT" -lt 3000 ]; then ok "h1 (hot) while the hold is on: admitted in $DT ms"; else bad "h1 (hot) while the hold is on: admitted after $DT ms"; fi ;;
  *) bad "h1 (hot) while the hold is on: $A" ;; esac
else bad "the hold released before h1 was sent (g2 waited $DT ms): $(lastrh)"; fi
# 4. g1's block: the hold releases, and a general send is admitted
if rh '0/0' $((VT / 1000 * 3 + 10)); then ok "the hold released once g1's block landed: $(lastrh)"; else bad "the hold did not release: $(lastrh)"; exit 1; fi
send "$g3"
case $A in *'"result":"0x'*) if [ "$DT" -lt 3000 ]; then ok "g3 (general) after the release: admitted in $DT ms"; else bad "g3 (general) after the release: admitted after $DT ms"; fi ;;
*) bad "g3 (general) after the release: $A" ;; esac
[ ! -s "$PFX.hookerr" ]

#!/bin/bash
# tests/xe/gpend.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): the
# RPC's reads of pooled general transactions. To the lone validator's RPC
# (port $1), in one burst (tests/xe/gpend_post.py: one keep-alive
# connection, every send pipelined, then every read as soon as they are
# answered):
#   a  GP_NA (4) funded senders' GP_NT (3) EIP-1559 TIP-20 transfers each, in
#      nonce order (node_load kind 0, nonces 1..GP_NT);
#   b  GP_NB (6) general 0x76 transactions from other funded senders: on 2D
#      nonce keys, paying the fee in AlphaUSD, sponsored by a fee payer
#      (kinds 2, 5 and 7);
#   g  GP_NG (4) other senders' GP_NT of the same kinds (0, 2, 5, 7) one nonce
#      past theirs (the account's, a 2D key's): queued, never included;
# then each a and g sender's eth_getTransactionCount at "latest" and
# "pending" and each transaction's eth_getTransactionByHash. A read before
# the a and b ones are included is the one that tells (a pending nonce past
# the latest, a pooled transaction): until the burst has both, up to 5
# attempts with fresh senders. Once GP_BLK (3) more blocks were finalized,
# each g transaction by hash again (the pool's pass over each block keeps
# them). Writes the bursts' lines to $2.gpr ("<attempt> <gpend_post.py's
# line>"), "<attempts> <head before> <head after the wait>" to $2.gp and
# the second g reads to $2.gpg ("<hash> <answer's hash> <its blockNumber>").
# Then, when general admission's process prints its stats line (once a
# second to $2.err, its gq field the questions answered so far), it waits
# for two more of them, so the last line tests/xe/gpend.sh reads counts
# every read here (the run stops once the hook returns, and the last g reads
# could otherwise land between a line and the stop: 38 of 50 answered).
# usage: gpend_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]
#   env: GP_NA, GP_NT, GP_NB, GP_NG, GP_BLK
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}
NA=${GP_NA:-4}; NT=${GP_NT:-3}; NB=${GP_NB:-6}; NG=${GP_NG:-4}; NBLK=${GP_BLK:-3}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
D=$(cd "$(dirname "$0")" && pwd -P)
: > "$PFX.hookerr"
err() { echo "gpend_send: $*" >> "$PFX.hookerr"; echo "gpend_send: $*" >&2; }
alive() { [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null; }
now_ms() { date +%s%3N; }
rpc() { curl -s -m 30 -X POST -H 'content-type: application/json' --data "$1" "http://127.0.0.1:$PORT" 2> /dev/null || :; }
head_n() { local h; h=$(rpc '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | jq -r '.result // empty' 2> /dev/null || :); [ -n "$h" ] && echo $((h)); }
# sign <set> <count> <the C line past the count>: "<set> <sender address> <raw>" lines onto $PFX.sends
sign() {
  { echo "C 1337 40000000000 300000 $(date +%s) $2 $3"; cat "$PFX.k$1"; } | "$LOAD" | awk '$1 == "X" { print $2, $4 }' > "$PFX.t$1"
  [ "$(wc -l < "$PFX.t$1")" = "$2" ] || { err "node_load signed $(wc -l < "$PFX.t$1") of $2 for set $1"; exit 1; }
  awk -v s="$1" 'NR == FNR { a[FNR - 1] = "0x" $3; next } { print s, a[$1], $2 }' "$PFX.k$1" "$PFX.t$1" >> "$PFX.sends"
}
: > "$PFX.gpr"
h0=$(head_n); a=0
while [ $a -lt 5 ] && alive; do
  a=$((a + 1)); o=$((300 + 50 * (a - 1)))
  "$KEYS" $o "$NA" | awk '{ $4 = 1; print }' > "$PFX.ka"
  "$KEYS" $((o + 10)) "$NB" | awk '{ $4 = 1; print }' > "$PFX.kb"
  # one nonce past the account's (1) and each 2D key's (0)
  "$KEYS" $((o + 20)) "$NG" | awk '{ $4 = 2; $5 = 1; $6 = 1; $7 = 1; $8 = 1; print }' > "$PFX.kg"
  : > "$PFX.sends"
  # C ... <count> <first> <valid secs> <w1559> <wproto> <w2d> <wfresh> <wexp> <wfee> <token> <fee token> <wkey> <wsponsor>
  sign a $((NA * NT)) "0 3600 1 0 0 0 0 0 $P0 $P1 0 0"
  sign b "$NB" "0 3600 0 0 1 0 0 1 $P0 $P1 0 1"
  sign g $((NG * NT)) "0 3600 1 0 1 0 0 1 $P0 $P1 0 1"
  python3 -I "$D/gpend_post.py" "$PORT" "$PFX.sends" "$PFX.burst" || err "attempt $a: gpend_post.py failed"
  sed "s/^/$a /" "$PFX.burst" >> "$PFX.gpr"
  # it told: a pending nonce read before all of its sender's landed, and a
  # pooled a or b transaction read before it landed
  dn=$(awk -v t="$NT" '$1 == "n" && $2 == "a" && $4 < 1 + t' "$PFX.burst" | wc -l)
  dt=$(awk '$1 == "t" && $2 != "g" && $7 == "null"' "$PFX.burst" | wc -l)
  [ "$dn" -eq 0 ] || [ "$dt" -eq 0 ] || break
done
h1=$(head_n || echo 0)
end=$(( $(now_ms) + 60000 ))
while [ "$(head_n || echo 0)" -lt $((h1 + NBLK)) ] && [ "$(now_ms)" -lt $end ] && alive; do sleep 0.2; done
h2=$(head_n || echo 0)
echo "$a ${h0:-0} $h2" > "$PFX.gp"
: > "$PFX.gpg"
for h in $(awk '$1 == "t" && $2 == "g" { print $3 }' "$PFX.burst"); do
  rpc "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getTransactionByHash\",\"params\":[\"$h\"]}" |
    jq -r --arg h "$h" '"\($h) \(.result.hash // "null") \(.result.blockNumber // "null")"' 2> /dev/null >> "$PFX.gpg" || echo "$h null null" >> "$PFX.gpg"
done
nst() { grep -ac '^node: mpool busy/rep/ops' "$PFX.err" 2> /dev/null || :; }
c0=$(nst); c0=${c0:-0}
if [ "$c0" -gt 0 ]; then
  end=$(( $(now_ms) + 5000 ))
  while [ "$(nst)" -lt $((c0 + 2)) ] && [ "$(now_ms)" -lt $end ] && alive; do sleep 0.2; done
fi
exit 0

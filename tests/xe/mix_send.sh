#!/bin/bash
# tests/xe/mix.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): a mixed
# load of hot transfers and general transactions on the lone xe validator's
# RPC (port $1), in one of two modes (MIX_MODE):
#
# share: the general tier's share of what lands when its transactions
#   outnumber the leader's old general slots (16,384). Signed ahead by
#   node_load from the 1000 senders the genesis funds: NH (4,000) hot
#   transfers (kind 8: 0x76 on the expiring nonce, pathUSD fees) and NG
#   (24,000) general ones in the weights 2:1:1:1 (kind 0 EIP-1559 TIP-20
#   transfers, kind 2 on 2D nonce keys, kind 5 paying fees in AlphaUSD, kind 7
#   sponsored by another sender, AlphaUSD fees), one hot after every NG/NH
#   general. After a warm-up (WARM, 500 hot, until included: the selection
#   measures their cost), right after a block, all of them at once over
#   CONNS (16) keep-alive connections (tests/xe/mix_post.py: a sender's on
#   one connection, in nonce order). Prints each block's general/hot
#   counts and writes "<offered %> <share %> <general landed by then %>
#   <admitted general> <admitted hot>" to $2.mix: the share is general's
#   share of what landed up to the block that holds the last hot one.
#
# exp: general transactions whose valid_before passed while they waited in
#   the mempool (run with TL_XE_GEN=G so the leader's G general slots are
#   full). Right after a block: F (G) EIP-1559 fillers that fill the slots,
#   then E (32) general 0x76 transactions on the expiring nonce valid EXPS
#   (4) s, then T (32) EIP-1559 tails and H (64) hot ones. Waits until the
#   fillers, tails and hot ones landed, then HOLDW (22) s more, and writes
#   "<fillers, tails and hot landed> <expiring landed> <stats lines from
#   the block of the last one landed> <of which with a waiting count not 0>"
#   to $2.mix; the waiting count is the RPC hold's (node/val_rpc.tl
#   vr_wait_cnt: TL_RPC_HOLD set so high it never holds), the hold2 field of
#   the "node: tip <n>" stats line (every ~10 s).
# usage: mix_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]
#   env: MIX_MODE (share), MIX_NG (24000), MIX_NH (4000), MIX_WARM (500), MIX_CONNS (16),
#        MIX_WAIT (120), MIX_G (64), MIX_E (32), MIX_T (32), MIX_H (64), MIX_EXPS (4), MIX_HOLDW (22)
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}
MODE=${MIX_MODE:-share}; CONNS=${MIX_CONNS:-16}; WAIT=${MIX_WAIT:-120}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
D=$(cd "$(dirname "$0")" && pwd -P)
: > "$PFX.hookerr"
err() { echo "mix_send: $*" >> "$PFX.hookerr"; echo "mix_send: $*" >&2; }
alive() { [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null; }
now_ms() { date +%s%3N; }
rpc() { curl -sf -m 60 -X POST -H 'content-type: application/json' --data-binary @- "http://127.0.0.1:$PORT"; }
call() { printf '{"jsonrpc":"2.0","id":1,"method":"%s","params":%s}' "$1" "$2" | rpc; }
head_n() { local h; h=$(call eth_blockNumber '[]' | jq -r '.result // empty' 2> /dev/null || :); [ -n "$h" ] && echo $((h)); }
# hashes <from> <to>: "<block> <tx hash>" for every transaction of those blocks
hashes() {
  local a=$1 b
  while [ "$a" -le "$2" ]; do
    b=$((a + 49)); [ $b -le "$2" ] || b=$2
    seq "$a" $b | awk '{ printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getBlockByNumber\",\"params\":[\"0x%x\",false]}", (NR > 1 ? "," : "["), $1, $1 } END { print "]" }' |
      rpc | jq -r '.[] | select(.result) | .id as $n | .result.transactions[] | "\($n) \(.)"' || return 1
    a=$((b + 1))
  done
}
# sign <out> <C line past chain, max fee, gas, now> <keys file>: "<sender> <raw>" lines
sign() {
  { echo "C 1337 40000000000 300000 $(date +%s) $2"; cat "$3"; } | "$LOAD" | awk '$1 == "X" { print $2, $4 }' > "$1"
}
# post <txs> <answers> <class>: the txs sent; "<hash> <class>" of each admitted one onto $PFX.cls
post() {
  python3 -I "$D/mix_post.py" "$PORT" "$1" "$2" "$CONNS" 32 || :
  grep -o '"result":"0x[0-9a-f]\{64\}"' "$2" | cut -d'"' -f4 | sed "s/$/ $3/" >> "$PFX.cls"
}
next_block() { local h0 end; h0=$(head_n); end=$(( $(now_ms) + 30000 )); while [ "$(head_n)" = "$h0" ] && [ "$(now_ms)" -lt $end ]; do sleep 0.05; done; }
: > "$PFX.cls"
"$KEYS" 0 1000 | awk '{ $4 = 1; print }' > "$PFX.keys"

if [ "$MODE" = share ]; then
  NG=${MIX_NG:-24000}; NH=${MIX_NH:-4000}; WARM=${MIX_WARM:-500}
  # C ... <count> <first> <valid secs> <w1559> <wproto> <w2d> <wfresh> <wexp> <wfee> <token> <fee token> <wkey> <wsponsor> [<wexpfee>]
  sign "$PFX.hot" "$((WARM + NH)) 0 120 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.keys"
  sign "$PFX.gen" "$NG 0 3600 2 0 1 0 0 1 $P0 $P1 0 1" "$PFX.keys"
  [ "$(wc -l < "$PFX.hot")" = $((WARM + NH)) ] && [ "$(wc -l < "$PFX.gen")" = "$NG" ] || { err "node_load signed $(wc -l < "$PFX.hot") hot, $(wc -l < "$PFX.gen") general"; exit 1; }
  head -n "$WARM" "$PFX.hot" > "$PFX.warm"; tail -n +"$((WARM + 1))" "$PFX.hot" > "$PFX.hot1"
  # one hot after every NG/NH general ones
  awk -v r=$((NG / NH)) 'NR == FNR { h[NR] = $0; nh = NR; next } { print; print "g" > "/dev/stderr"; if (FNR % r == 0 && j < nh) { print h[++j]; print "h" > "/dev/stderr" } } END { while (j < nh) { print h[++j]; print "h" > "/dev/stderr" } }' "$PFX.hot1" "$PFX.gen" > "$PFX.all" 2> "$PFX.allc"
  if [ "$WARM" -gt 0 ]; then
    post "$PFX.warm" "$PFX.wans" w
    wa=$(grep -c ' w$' "$PFX.cls" || :); h0=$(head_n); end=$(( $(now_ms) + 60000 )); inc=0
    while [ "$inc" -lt "$wa" ] && [ "$(now_ms)" -lt $end ] && alive; do
      sleep 0.5; hd=$(head_n || echo "$h0")
      [ "$hd" -le "$h0" ] || inc=$(hashes $((h0 + 1)) "$hd" | wc -l)
    done
    echo "mix_send: warm-up: $wa of $WARM hot admitted, $inc included"
  fi
  next_block
  h0=$(head_n); t=$(now_ms)
  python3 -I "$D/mix_post.py" "$PORT" "$PFX.all" "$PFX.ans" "$CONNS" 32 || :
  paste -d' ' "$PFX.ans" "$PFX.allc" | sed -n 's/.*"result":"\(0x[0-9a-f]\{64\}\)".* \([gh]\)$/\1 \2/p' >> "$PFX.cls"
  ag=$(grep -c ' g$' "$PFX.cls" || :); ah=$(grep -c ' h$' "$PFX.cls" || :)
  echo "mix_send: sent $((NG + NH)) in $(( $(now_ms) - t )) ms after block $h0: admitted $ag general, $ah hot"
  [ "$ag" = "$NG" ] && [ "$ah" = "$NH" ] || err "admitted $ag of $NG general, $ah of $NH hot: $(grep -v '"result":"0x' "$PFX.ans" | sort | uniq -c | sort -rn | head -n 2 | tr '\n' ' ' | cut -c1-300)"
  end=$(( $(now_ms) + WAIT * 1000 )); inc=0; tot=$((ag + ah))
  while :; do
    hd=$(head_n || :)
    if [ -n "$hd" ] && [ "$hd" -gt "$h0" ]; then hashes $((h0 + 1)) "$hd" > "$PFX.inc" || :; inc=$(wc -l < "$PFX.inc"); fi
    [ "$inc" -lt "$tot" ] && [ "$(now_ms)" -lt $end ] && alive || break
    sleep 1
  done
  # each block's general/hot, the block of the last hot one, the share up to it
  awk 'NR == FNR { c[$1] = $2; next } ($2 in c) { n[$1, c[$2]]++; if ($1 > mb) mb = $1; if (c[$2] == "h" && $1 > lh) lh = $1 }
       END { for (b = 0; b <= mb; b++) if (n[b, "g"] + n[b, "h"] > 0) printf "%s%d:%d/%d", (s++ ? " " : ""), b, n[b, "g"], n[b, "h"]; print ""; print lh + 0 }' "$PFX.cls" "$PFX.inc" > "$PFX.blk"
  echo "mix_send: landed per block (block:general/hot): $(head -n 1 "$PFX.blk")"
  lh=$(sed -n 2p "$PFX.blk")
  awk -v lh="$lh" -v ng="$NG" -v nh="$NH" -v ag="$ag" -v ah="$ah" 'NR == FNR { c[$1] = $2; next } ($2 in c) && $1 <= lh { n[c[$2]]++ }
       END { g = n["g"] + 0; h = n["h"] + 0; printf "%.1f %.1f %.1f %d %d\n", 100 * ng / (ng + nh), (g + h ? 100 * g / (g + h) : 0), (ag ? 100 * g / ag : 0), ag, ah }' "$PFX.cls" "$PFX.inc" > "$PFX.mix"
  echo "mix_send: offered/share/general landed by the last hot's block $lh (%): $(cat "$PFX.mix")"
  [ "$inc" -ge "$tot" ] || err "$inc of $tot landed after $WAIT s"
  exit 0
fi

# exp
G=${MIX_G:-64}; E=${MIX_E:-32}; T=${MIX_T:-32}; H=${MIX_H:-64}; EXPS=${MIX_EXPS:-4}; HOLDW=${MIX_HOLDW:-22}
sed -n "1,${G}p" "$PFX.keys" > "$PFX.kf"; sed -n "101,$((100 + E))p" "$PFX.keys" > "$PFX.ke"
sed -n "201,$((200 + T))p" "$PFX.keys" > "$PFX.kt"; sed -n "401,$((400 + H))p" "$PFX.keys" > "$PFX.kh"
sign "$PFX.fill" "$G 0 3600 1 0 0 0 0 0 $P1 $P0 0 0" "$PFX.kf"
sign "$PFX.tail" "$T 0 3600 1 0 0 0 0 0 $P1 $P0 0 0" "$PFX.kt"
sign "$PFX.hot" "$H 0 120 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.kh"
next_block
h0=$(head_n)
# kind 4: a general 0x76 on the expiring nonce, valid_before now + EXPS
sign "$PFX.exp" "$E 0 $EXPS 0 0 0 0 1 0 $P1 $P0 0 0" "$PFX.ke"
[ "$(cat "$PFX.fill" "$PFX.exp" "$PFX.tail" "$PFX.hot" | wc -l)" = $((G + E + T + H)) ] || { err "node_load signed too few"; exit 1; }
post "$PFX.fill" "$PFX.fans" f
post "$PFX.exp" "$PFX.eans" e
post "$PFX.tail" "$PFX.tans" t
post "$PFX.hot" "$PFX.hans" h
af=$(grep -c ' f$' "$PFX.cls" || :); ae=$(grep -c ' e$' "$PFX.cls" || :); at=$(grep -c ' t$' "$PFX.cls" || :); ah=$(grep -c ' h$' "$PFX.cls" || :)
echo "mix_send: admitted fillers $af/$G, expiring $ae/$E, tails $at/$T, hot $ah/$H"
[ "$af" = "$G" ] && [ "$ae" = "$E" ] && [ "$at" = "$T" ] && [ "$ah" = "$H" ] || err "not all admitted: $(cat "$PFX.fans" "$PFX.eans" "$PFX.tans" "$PFX.hans" | grep -v '"result":"0x' | head -n 2 | tr '\n' ' ' | cut -c1-300)"
# until the fillers, tails and hot ones landed (the blocks above h0 read whole)
want=$((af + at + ah)); end=$(( $(now_ms) + WAIT * 1000 )); got=0; ge=0; bl=0
while :; do
  hd=$(head_n || :)
  if [ -n "$hd" ] && [ "$hd" -gt "$h0" ]; then
    hashes $((h0 + 1)) "$hd" > "$PFX.inc" || :
    read -r got ge bl < <(awk 'NR == FNR { c[$1] = $2; next } ($2 in c) { if (c[$2] == "e") e++; else { g++; if ($1 > b) b = $1 } } END { print g + 0, e + 0, b + 0 }' "$PFX.cls" "$PFX.inc")
  fi
  [ "$got" -lt "$want" ] && [ "$(now_ms)" -lt $end ] && alive || break
  sleep 0.5
done
echo "mix_send: landed $got of $want fillers, tails and hot (the last in block $bl), $ge of $ae expiring"
# the RPC hold's waiting count on the stats lines from block bl on (node: tip <n> ... hold2 back/ms/wait/...,
# every ~10 s): HOLDW s of them
sleep "$HOLDW"
grep -a 'node: tip .*hold2 back/ms/wait' "$PFX.err" 2> /dev/null | sed -n 's|.*node: tip \([0-9]*\) .*hold2 back/ms/wait/ring/bw/lag [0-9]*/[0-9]*/\([0-9]*\)/.*|\1 \2|p' > "$PFX.hw"
read -r nl nb < <(awk -v b="$bl" '$1 >= b { n++; if ($2 != 0) z++ } END { print n + 0, z + 0 }' "$PFX.hw")
echo "mix_send: the hold's waiting counts (tip:count) from block $bl: $(awk -v b="$bl" '$1 >= b { printf "%s%d:%d", (s++ ? " " : ""), $1, $2 }' "$PFX.hw")"
echo "$got $ge $nl $nb" > "$PFX.mix"
[ "$got" = "$want" ] || err "landed $got of $want fillers, tails and hot"
exit 0

#!/bin/bash
# tests/xe/hol.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): hot
# transfers pipelined behind general transactions on the same connections
# while the lone xe validator (RPC port $1) builds big blocks back to back.
# Signed ahead by node_load from the 1000 senders the genesis funds:
#   - flood: HOL_NF (40,000) hot transfers (kind 8: 0x76 on the expiring
#     nonce, pathUSD fees), sent over HOL_FC (4) connections, HOL_FW (256)
#     unanswered on each: they keep the pool deep, so the leader builds
#     big blocks one after another;
#   - probe: HOL_NPG (2,000) general transactions (kind 0 EIP-1559 TIP-20
#     transfers, kind 2 on 2D nonce keys, kind 5 paying fees in AlphaUSD,
#     kind 7 sponsored, in the weights 2:1:1:1) and HOL_NPH (3,000) hot
#     transfers, two general in every five, over HOL_PC (8) connections,
#     HOL_PW (32) unanswered on each, a sender's on one connection in nonce
#     order (tests/xe/hol_post.py), so a hot request often waits behind a
#     general one on its connection.
# After a warm-up (HOL_WARM, 500 hot, until included: the selection measures
# their cost), right after a block, both at once. Then until all landed.
# Writes "<probe hot answers sent during the flood> <their p50 ms> <p90 ms>
# <probe answers during the flood> <the flood's ms> <the busy blocks' median
# build ms> <busy blocks>" to $2.hol, where the flood lasts from the first
# send to the flood's last answer, and a busy block is one the leader built
# from more than HOL_BUSY (2,000) transactions (its XP line: sel_us + exe_us
# + seal_us + fin_us).
# usage: hol_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]
#   env: HOL_NF, HOL_FC, HOL_FW, HOL_NPG, HOL_NPH, HOL_PC, HOL_PW, HOL_WARM,
#        HOL_BUSY, HOL_SIGNP (4), HOL_WAIT (180), HOL_TMO (60: s a connection
#        waits for its next answer before it gives up, its rest "no answer")
set -u
PORT=$1; PFX=$2; KEYS=$3; LOAD=$4; VPID=${5:-}
NF=${HOL_NF:-40000}; FC=${HOL_FC:-4}; FW=${HOL_FW:-256}
NPG=${HOL_NPG:-2000}; NPH=${HOL_NPH:-3000}; PC=${HOL_PC:-8}; PW=${HOL_PW:-32}
WARM=${HOL_WARM:-500}; BUSY=${HOL_BUSY:-2000}; SIGNP=${HOL_SIGNP:-4}; WAIT=${HOL_WAIT:-180}; TMO=${HOL_TMO:-60}
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
D=$(cd "$(dirname "$0")" && pwd -P)
: > "$PFX.hookerr"
err() { echo "hol_send: $*" >> "$PFX.hookerr"; echo "hol_send: $*" >&2; }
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
next_block() { local h0 end; h0=$(head_n); end=$(( $(now_ms) + 30000 )); while [ "$(head_n)" = "$h0" ] && [ "$(now_ms)" -lt $end ]; do sleep 0.02; done; }
"$KEYS" 0 1000 | awk '{ $4 = 1; print }' > "$PFX.keys"

# sign: the warm-up and the flood in SIGNP node_load runs at once (C ... <count>
# <first> <valid secs> <w1559> <wproto> <w2d> <wfresh> <wexp> <wfee> <token>
# <fee token> <wkey> <wsponsor> [<wexpfee>]), the probe's general and hot
t=$(now_ms)
NT=$((WARM + NF)); per=$(( (NT + SIGNP - 1) / SIGNP )); i=0
while [ $i -lt "$SIGNP" ]; do
  f=$((i * per)); c=$per; [ $((f + c)) -le "$NT" ] || c=$((NT - f))
  sign "$PFX.f.$i" "$c $f 240 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.keys" &
  i=$((i + 1))
done
sign "$PFX.pg" "$NPG 0 3600 2 0 1 0 0 1 $P0 $P1 0 1" "$PFX.keys" &
sign "$PFX.ph" "$NPH $NT 240 0 0 0 0 0 0 $P1 $P0 0 0 1" "$PFX.keys" &
wait
cat "$PFX".f.[0-9]* > "$PFX.fall"; rm -f "$PFX".f.[0-9]*
[ "$(wc -l < "$PFX.fall")" = "$NT" ] && [ "$(wc -l < "$PFX.pg")" = "$NPG" ] && [ "$(wc -l < "$PFX.ph")" = "$NPH" ] ||
  { err "node_load signed $(wc -l < "$PFX.fall") of $NT hot, $(wc -l < "$PFX.pg") of $NPG general, $(wc -l < "$PFX.ph") of $NPH probe hot"; exit 1; }
head -n "$WARM" "$PFX.fall" > "$PFX.warm"; tail -n +"$((WARM + 1))" "$PFX.fall" > "$PFX.flood"
# the probe: two general in every five, in file order (one sender's general ones in nonce order)
awk 'NR == FNR { h[++nh] = $0; next } { g[++ng] = $0 }
     END { i = 0; j = 0; while (i < ng || j < nh) { for (k = 0; k < 2 && i < ng; k++) { split(g[++i], a, " "); print a[1], "g", a[2] }
           for (k = 0; k < 3 && j < nh; k++) { split(h[++j], a, " "); print a[1], "h", a[2] } } }' "$PFX.ph" "$PFX.pg" > "$PFX.probe"
echo "hol_send: signed $NT hot, $NPG general and $NPH probe hot in $(( $(now_ms) - t )) ms"

# the warm-up
h0=$(head_n)
python3 -I "$D/hol_post.py" "$PORT" "$PFX.warm" /dev/null "$PFX.wans" "$FC" 1 32 1 "$TMO" || :
wa=$(grep -c '"result":"0x[0-9a-f]\{64\}"' "$PFX.wans" || :); end=$(( $(now_ms) + 60000 )); inc=0
# every warm-up request answered and admitted (a connection that stops
# leaves its rest "no answer" after HOL_TMO s)
[ "$wa" = "$WARM" ] || err "warm-up: admitted $wa of $WARM, $(grep -c '"no answer"' "$PFX.wans" || :) not answered"
while [ "$inc" -lt "$wa" ] && [ "$(now_ms)" -lt $end ] && alive; do
  sleep 0.5; hd=$(head_n || echo "$h0")
  [ "$hd" -le "$h0" ] || inc=$(hashes $((h0 + 1)) "$hd" | wc -l)
done
echo "hol_send: warm-up: $wa of $WARM hot admitted, $inc included"

# the flood and the probe at once, right after a block
next_block
h0=$(head_n); t=$(now_ms)
python3 -I "$D/hol_post.py" "$PORT" "$PFX.flood" "$PFX.probe" "$PFX.ans" "$FC" "$PC" "$FW" "$PW" "$TMO" || :
na=$(grep -c '"result":"0x[0-9a-f]\{64\}"' "$PFX.ans" || :); nt=$(wc -l < "$PFX.ans")
echo "hol_send: sent $nt in $(( $(now_ms) - t )) ms after block $h0: $na admitted"
[ "$na" = "$nt" ] || err "admitted $na of $nt: $(grep -v '"result":"0x' "$PFX.ans" | cut -d' ' -f5- | sort | uniq -c | sort -rn | head -n 2 | tr '\n' ' ' | cut -c1-300)"
# a connection that stopped getting answers (its requests after it "no
# answer"): which, after how many
paste -d' ' <(awk '{ print $1 }' "$PFX.flood" "$PFX.probe") <(cut -d' ' -f1,4 "$PFX.ans") |
  awk -v fc="$FC" -v pc="$PC" '{ c = ($2 == "f") ? "flood " ($1 % fc) : "probe " ($1 % pc); n[c]++; if ($3 < 0) s[c]++; else a[c]++ }
    END { for (c in s) printf "connection %s: no answer after %d of %d\n", c, a[c], n[c] }' > "$PFX.stuck"
[ ! -s "$PFX.stuck" ] || err "a connection stopped getting answers: $(head -n 3 "$PFX.stuck" | tr '\n' ';')"
sed -n 's/^\([fp]\) \([gh]\) .*"result":"\(0x[0-9a-f]\{64\}\)".*/\3 \1\2/p' "$PFX.ans" > "$PFX.cls"
end=$(( $(now_ms) + WAIT * 1000 )); inc=0
while :; do
  hd=$(head_n || :)
  if [ -n "$hd" ] && [ "$hd" -gt "$h0" ]; then hashes $((h0 + 1)) "$hd" > "$PFX.inc" || :; inc=$(wc -l < "$PFX.inc"); fi
  [ "$inc" -lt "$na" ] && [ "$(now_ms)" -lt $end ] && alive || break
  sleep 1
done
[ "$inc" -ge "$na" ] || err "$inc of $na landed after $WAIT s"
# each block's flood/probe general/probe hot
awk 'NR == FNR { c[$1] = $2; next } ($2 in c) { n[$1, c[$2]]++; if ($1 > mb) mb = $1; if (mn == "" || $1 < mn) mn = $1 }
     END { for (b = mn; b <= mb; b++) printf "%s%d:%d/%d/%d", (s++ ? " " : ""), b, n[b, "fh"], n[b, "pg"], n[b, "ph"]; print "" }' "$PFX.cls" "$PFX.inc" > "$PFX.blk"
echo "hol_send: landed per block (block:flood/probe general/probe hot): $(cat "$PFX.blk")"
# the busy blocks' build time from the validator's XP lines (n= sel_us= exe_us= seal_us= fin_us=)
cat "$PFX.out" "$PFX.err" 2> /dev/null | grep -a '^XP ' |
  awk -v b="$BUSY" '{ n = 0; u = 0; for (i = 1; i <= NF; i++) { split($i, kv, "="); if (kv[1] == "n") n = kv[2]; if (kv[1] == "sel_us" || kv[1] == "exe_us" || kv[1] == "seal_us" || kv[1] == "fin_us") u += kv[2] } if (n + 0 > b) print int(u / 1000) }' | sort -n > "$PFX.bms"
nb=$(wc -l < "$PFX.bms"); bmed=$(awk '{ a[NR] = $1 } END { print (NR ? a[int((NR + 1) / 2)] : 0) }' "$PFX.bms")
echo "hol_send: busy blocks' build ms (over $BUSY transactions): $(tr '\n' ' ' < "$PFX.bms")"
# the flood: from the first send to the flood's last answer; the probe's hot
# answers sent in it, their latency; the probe's answers in it
awk '$4 > 0 { if (t0 == "" || $3 < t0) t0 = $3; if ($1 == "f" && $4 > t1) t1 = $4 } END { print t0, t1 }' "$PFX.ans" > "$PFX.win"
read -r w0 w1 < "$PFX.win"
awk -v w1="$w1" '$1 == "p" && $4 > 0 && $3 <= w1 && $2 == "h" { print $4 - $3 }' "$PFX.ans" | sort -n > "$PFX.lat"
nl=$(wc -l < "$PFX.lat")
pct() { awk -v q="$1" '{ a[NR] = $1 } END { if (!NR) { print -1; exit } k = int(NR * q + 0.5); if (k < 1) k = 1; print int(a[k]) }' "$PFX.lat"; }
p50=$(pct 0.5); p90=$(pct 0.9)
pa=$(awk -v w1="$w1" '$1 == "p" && $4 > 0 && $4 <= w1' "$PFX.ans" | wc -l)
wms=$(awk -v a="$w0" -v b="$w1" 'BEGIN { print int(b - a) }')
echo "hol_send: the flood lasted $wms ms; in it the probe had $pa answers ($(( pa * 1000 / (wms + 1) ))/s); its $nl hot ones sent in it answered in p50 $p50 ms, p90 $p90 ms"
echo "$nl $p50 $p90 $pa $wms $bmed $nb" > "$PFX.hol"
exit 0

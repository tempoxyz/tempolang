#!/usr/bin/env bash
# Pre-signed transaction blast: the offered rate a devnet's RPC takes when
# signing is not in the way. Signs every transaction first, offline
# (drivers/node_load.tl, one process per shard of the senders, all at
# once), then runs SENDERS drivers/loadgen.tl processes side by side, each
# over CONNS raw HTTP/1.1 keep-alive connections with BATCH
# eth_sendRawTransaction calls per request and RATE/SENDERS tx/s
# (RATE 0: as fast as the RPC answers), each sending its own shard's file.
# Senders are the generate-localnet mnemonic accounts FIRST..FIRST+ACCOUNTS-1
# (fund them first: scripts/mixnet/fund.sh); each signs PER transactions
# (default RATE * SECS / ACCOUNTS, at least 1; with RATE 0, 50), from the
# chain's nonces (protocol and 2D keys 1..4, and the access key, read
# as scripts/mixnet/load.sh does), with load.sh's MIX weights (default
# "1": only EIP-1559 TIP-20 transfers, the cheapest to check).
# Prints the signing time, each loadgen's T line ("blast sender <i> T ..."),
# the first error answers, then
#   blast offered=<tx/s written, all senders, over the longest send>
#         sent=<n> ok=<accepted> err=<refused> sign_s=<s> send_ms=<ms>
#         landed=<transactions in the blocks from the first send to SETTLE s
#         after the last> blocks=<n>
# usage: scripts/mixnet/blast.sh [rpc url] [seconds, default 30]
# env: MIXNET (default ~/mixnet/net; the rpc defaults to its first tempo
#      validator), RATE (total tx/s, default 0), ACCOUNTS (default 400),
#      FIRST (default 10), PER, SENDERS (default 4), CONNS (per sender,
#      default 8), BATCH (default 100), MIX, TOKEN (default pathUSD),
#      FEE_TOKEN (default 0x20c0..01), GAS (default 300000), MAXFEE (default
#      20 gwei), VALID (default 3600), SETTLE (default 10), BLAST_DIR
#      (default MIXNET/blast), MNEMONIC
set -u
D=$(cd "$(dirname "$0")" && pwd); R=$(cd "$D/../.." && pwd)
MIXNET=${MIXNET:-$HOME/mixnet/net}
RPC=${1:-}; SECS=${2:-30}
if [ -z "$RPC" ]; then
  for d in "$MIXNET"/run/*; do [ -f "$d/rpc" ] && [ "$(cat "$d/kind")" = tempo ] && { RPC=$(cat "$d/rpc"); break; }; done
fi
[ -n "$RPC" ] || { echo "blast.sh: no rpc" >&2; exit 2; }
HP=${RPC#http://}; HP=${HP%%/*}; H=${HP%:*}; P=${HP##*:}
[ "$H" = localhost ] && H=127.0.0.1
case $H in *[!0-9.]*) H=$(getent ahostsv4 "$H" | awk 'NR == 1 { print $1 }') ;; esac
RATE=${RATE:-0}; ACCOUNTS=${ACCOUNTS:-400}; FIRST=${FIRST:-10}
SENDERS=${SENDERS:-4}; CONNS=${CONNS:-8}; BATCH=${BATCH:-100}; MIX=${MIX:-1}
if [ "$RATE" -gt 0 ]; then PER=${PER:-$(( (RATE * SECS + ACCOUNTS - 1) / ACCOUNTS ))}; else PER=${PER:-50}; fi
set -- $MIX 0 0 0 0 0 0 0 0; MIX6="$1 $2 $3 $4 $5 $6"; MIXX="$7 $8"
TOKEN=${TOKEN:-0x20c0000000000000000000000000000000000000}
FEE_TOKEN=${FEE_TOKEN:-0x20c0000000000000000000000000000000000001}
GAS=${GAS:-300000}; VALID=${VALID:-3600}; SETTLE=${SETTLE:-10}; MAXFEE=${MAXFEE:-20000000000}
MNEMONIC=${MNEMONIC:-test test test test test test test test test test test junk}
W=${BLAST_DIR:-$MIXNET/blast}; mkdir -p "$W"
build() { # build <out> <files under src-tl>
  local o=$1; shift
  [ -x "$o" ] && return 0
  for x in "$@"; do cat "$R/src-tl/$x"; printf '\n\034'; done |
    nice -n 10 "$R/seed/tlc" build0 > "$o.tmp" && chmod +x "$o.tmp" && mv "$o.tmp" "$o" || { echo "blast.sh: build of $o failed" >&2; exit 1; }
}
build "$W/node_load" rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl \
  crypto/secp256k1_sign.tl drivers/node_load.tl
build "$W/loadgen" rt.tl drivers/loadgen.tl
rpc() { curl -sf -m "${2:-20}" -X POST -H 'content-type: application/json' --data @"$1" "$RPC"; }
q1() { curl -sf -m 10 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":[${2:-}]}" "$RPC" | jq -r .result; }
CID=$(printf '%d' "$(q1 eth_chainId)") || { echo "blast.sh: rpc $RPC down" >&2; exit 1; }
# keys, kept across runs: "<key> <address> <access key> <its address>"
KF=$W/keys-$FIRST-$ACCOUNTS
if [ ! -s "$KF" ]; then
  seq 0 $((ACCOUNTS - 1)) | xargs -P 8 -I{} sh -c '
    k=$(cast wallet private-key "$1" $(($2 + {}))); a=$(cast wallet address --private-key "$k")
    ak=$(cast keccak "$k"); aa=$(cast wallet address --private-key "$ak"); echo "{} $k $a $ak $aa"' _ "$MNEMONIC" "$FIRST" |
    sort -n | cut -d' ' -f2- > "$KF.tmp" && mv "$KF.tmp" "$KF"
fi
[ "$(wc -l < "$KF")" = "$ACCOUNTS" ] || { echo "blast.sh: keys incomplete" >&2; exit 1; }
# the chain's nonces, as load.sh's chain_nonces: "<sender> <protocol> <key1>
# .. <key4> <access key 2 when the chain has it, else 0>"
NM=0x4e4f4e4345000000000000000000000000000000
KC=0xaaaaaaaa00000000000000000000000000000000
awk -v nm="$NM" -v kc="$KC" 'BEGIN { printf "[" } {
  a = tolower(substr($2, 3)); id = (NR - 1) * 6
  printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getTransactionCount\",\"params\":[\"%s\",\"latest\"]}", (NR > 1 ? "," : ""), id, $2
  for (j = 1; j <= 4; j++) printf ",{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_call\",\"params\":[{\"to\":\"%s\",\"data\":\"0x89535803000000000000000000000000%s%064x\"},\"latest\"]}", id + j, nm, a, j
  printf ",{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_call\",\"params\":[{\"to\":\"%s\",\"data\":\"0xbc298553000000000000000000000000%s000000000000000000000000%s\"},\"latest\"]}", id + 5, kc, a, tolower(substr($4, 3))
} END { printf "]" }' "$KF" > "$W/nq.json"
rpc "$W/nq.json" 60 | jq -r 'sort_by(.id) | .[] | "\(.id) \(.result // "x")"' |
  awk 'function hx(s,  i, v) { s = tolower(s); sub(/^0x/, "", s); v = 0
      for (i = 1; i <= length(s); i++) v = v * 16 + index("0123456789abcdef", substr(s, i, 1)) - 1
      return v }
    { k = int($1 / 6)
      if ($1 % 6 == 5) x = ($2 == "x" ? 0 : (substr($2, 3 + 128, 64) ~ /[1-9a-f]/ ? 2 : 0)); else x = ($2 == "x" ? 0 : hx($2))
      v[k] = v[k] " " x } END { for (k in v) print k v[k] }' | sort -n > "$W/chain"
[ "$(wc -l < "$W/chain")" = "$ACCOUNTS" ] || { echo "blast.sh: nonce read incomplete" >&2; exit 1; }
FRESH=$(( $(date +%s) * 1000 ))
paste -d ' ' "$KF" "$W/chain" | awk -v f="$FRESH" '{ print "K", $1, $2, $6, $7, $8, $9, $10, f, $3, $4, $11 }' > "$W/k"
# sign: shard s takes senders s, s + SENDERS, ..
t0=$(date +%s.%N)
s=0
while [ "$s" -lt "$SENDERS" ]; do
  awk -v s="$s" -v n="$SENDERS" '(NR - 1) % n == s' "$W/k" > "$W/k$s"
  c=$(( $(wc -l < "$W/k$s") * PER ))
  { echo "C $CID $MAXFEE $GAS $(date +%s) $c $((s * 100000000)) $VALID $MIX6 $TOKEN $FEE_TOKEN $MIXX"; cat "$W/k$s"; } |
    nice -n 5 "$W/node_load" | awk '$1 == "X"' > "$W/tx$s" &
  s=$((s + 1))
done
wait
SIGN=$(awk -v a="$t0" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }')
echo "blast: rpc=$RPC chain=$CID senders=$SENDERS conns=$CONNS batch=$BATCH rate=$RATE accounts=$ACCOUNTS per=$PER mix=[$MIX6 $MIXX] signed=$(cat "$W"/tx* | wc -l) in ${SIGN}s"
B0=$(printf '%d' "$(q1 eth_blockNumber)")
s=0
while [ "$s" -lt "$SENDERS" ]; do
  "$W/loadgen" "$H:$P" "$W/tx$s" "$CONNS" "$BATCH" $(( RATE / SENDERS )) "$SECS" > "$W/out$s" 2> "$W/err$s" &
  s=$((s + 1))
done
wait
sleep "$SETTLE"
B1=$(printf '%d' "$(q1 eth_blockNumber)")
s=0
while [ "$s" -lt "$SENDERS" ]; do echo "blast sender $s $(grep '^T ' "$W/out$s")"; s=$((s + 1)); done
cat "$W"/err* | head -c 600; echo
seq $((B0 + 1)) "$B1" | awk 'BEGIN { printf "[" } { printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getBlockTransactionCountByNumber\",\"params\":[\"0x%x\"]}", (NR > 1 ? "," : ""), $1, $1 } END { printf "]" }' > "$W/bq.json"
LANDED=0
[ "$B1" -gt "$B0" ] && LANDED=$(rpc "$W/bq.json" 60 | jq '[.[] | .result // "0x0" | ltrimstr("0x") | explode | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end))] | add')
cat "$W"/out* | awk -v sign="$SIGN" -v landed="$LANDED" -v blocks=$((B1 - B0)) '$1 == "T" {
    for (i = 2; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
    sent += v["sent"]; ok += v["ok"]; err += v["err"]; off += v["offered"]; if (v["ms"] > ms) ms = v["ms"] }
  END { printf "blast offered=%d sent=%d ok=%d err=%d sign_s=%s send_ms=%d landed=%d blocks=%d\n", off, sent, ok, err, sign, ms, landed, blocks }'

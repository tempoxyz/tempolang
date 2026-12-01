#!/bin/sh
# Block parts version 2 (short ids: net/bparts.tl, node/val_glue.tl
# vg_bp2_*; docs/engine/bparts_shortid.md) between tempolang validators, on
# tests/node/tlnet's network (5 of the 7-validator localnet, slots 2..6, from
# genesis on loopback, gossip to all, "G *") with TL_BP_V=2 on every node:
# each proposer sends its finished block's parts as 8-byte ids, which the
# others resolve in their mempools and rebuild the block from. The load goes
# through the RPC (eth_sendRawTransaction, tests/xe/big_post.py), key k's
# pre-signed EIP-1559 pathUSD transfers to slot 2 + k only, so every other
# validator holds them by gossip alone. Checks:
#  - the five finalize and agree on every digest, every transfer is
#    included and every proposal verifies (invalid 0, no X line);
#  - ids were sent and received, blocks were rebuilt from them ("bp2
#    ids/full/miss/amb/built/ldbad/unused/c3skip/hello/stx" sums: built
#    above 0, ldbad 0), HELLOs exchanged;
#  - CH3=0 (TL_BP_CH3=0): the channel 3 copy was left out for v2 peers
#    (c3skip above 0), so the rebuilt blocks and the resolver alone carried
#    the blocks;
#  - the proposers took their seal's hashes for the ids ("bp2f
#    late/req/rsp/got/fbad/ftmo/hxr/rqin" sums: hxr above 0);
#  - MISS=<n> (TL_BP2_MISS: every n-th received id taken as missing, never
#    looked up again): those ids fetched from the stream's leader (REQs
#    sent and answered, transactions fetched above 0, none bad) and their
#    blocks rebuilt;
#  - RSP0=<n> (TL_BP2_RSP0: every n-th REQ answered with nothing held, with
#    MISS): streams left unused (unused above 0), and the blocks still came
#    (on channel 3, or with CH3=0 through the resolver);
#  - FULL=<n> (TL_BP2_FULL): every n-th transaction sent whole (full above
#    0), rebuilt blocks still verify.
# Prints the sums and the part bytes per transaction sent (bp sent bytes
# over bp2 stx: a smoke number of this host, not a benchmark).
# usage: tests/node/tlnet/bp2.sh <tlc>   (from the repository root; needs curl, jq, python3)
# env: TLNET_BIN (the validator; default built from this tree), NONCES (2000),
#      CHUNK (500), FEED_MS (300), WAIT (seconds, 240), PORT (RPC base port,
#      18980), CH3 (1), MISS (0), RSP0 (0), FULL (0), KEEP, LOGS
#      (the consensus ports are the localnet's 8200..8600: one run per host,
#      tests/node/tlnet/lock.sh)
set -eu
TLC=$1
D=$(pwd)/tests/node/tlnet
S=$(pwd)/src-tl
OUT=$(mktemp -d)
PIDS=""
stop() { for p in $PIDS; do kill $p 2> /dev/null || :; done; for p in $PIDS; do wait $p 2> /dev/null || :; done; PIDS=""; }
trap 'stop; rm -rf "$OUT"' EXIT
V=${TLNET_BIN:-}
if [ -z "$V" ]; then V=$OUT/val; sh scripts/node-devnet/build-validator.sh "$TLC" "$V" > "$OUT/build.log" 2>&1 || { tail -n 3 "$OUT/build.log"; echo "tlnet bp2: FAIL validator build"; exit 1; }; fi
for x in rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl \
  crypto/secp256k1_sign.tl drivers/tx_sign.tl; do cat "$S/$x"; printf '\n\034'; done | "$TLC" build0 > "$OUT/sign"
chmod +x "$OUT/sign"
. "$D/lock.sh"
tlnet_lock
B=${PORT:-18980}; W=${WAIT:-240}; N=${NONCES:-2000}; CH=${CHUNK:-500}; FMS=${FEED_MS:-300}
C3=${CH3:-1}; MS=${MISS:-0}; FU=${FULL:-0}; RZ=${RSP0:-0}
gzip -dc $D/genesis.json.gz > "$OUT/genesis.json"
gzip -dc $D/node0.txt.gz > "$OUT/node0.txt"
SLOTS="2 3 4 5 6"
while read -r i k s; do echo "$k" > "$OUT/key$i"; echo "$s" > "$OUT/share$i"; done < $D/slots.txt
KEYS="ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d 5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a 7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6 47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a"
ADDRS="f39fd6e51aad88f6f4ce6ab8827279cfffb92266 70997970c51812dc3a010c7d01b50e0d17dc79c8 3c44cdddb6a900fa2b585dd299e03d12fa4293bc 90f79bf6eb2c4f870365e785982e1f101e93b906 15d34aaf54267db7d7c367839aaf71a00a2c6a65"
P=20c0000000000000000000000000000000000000
A1=70997970c51812dc3a010c7d01b50e0d17dc79c8
k=0
for key in $KEYS; do
  j=0; while [ $j -lt "$N" ]; do printf 'E %s 1337 %d 1000000000 40000000000 300000 %s 0 a9059cbb000000000000000000000000%s%064x\n' "$key" $j $P $A1 $((j + 1)); j=$((j + 1)); done | "$OUT/sign" > "$OUT/raw$k"
  [ "$(grep -c '^0x' "$OUT/raw$k")" = "$N" ] || { echo "tlnet bp2: FAIL signing key $k"; exit 1; }
  k=$((k + 1))
done
for i in $SLOTS; do
  : > "$OUT/m$i"
  { echo "M $OUT/m$i"; echo "H $((B + i))"; echo "G *"; echo "I 2"; echo "P 0"; cat "$OUT/node0.txt"; } > "$OUT/in$i"
  env TL_BP_V=2 TL_BP_CH3=$C3 TL_BP2_MISS=$MS TL_BP2_RSP0=$RZ TL_BP2_FULL=$FU "$V" "8${i}00" "$(cat "$OUT/key$i")" "$OUT/share$i" "$OUT/genesis.json" 1000 "$OUT/j$i" 2000 0 < "$OUT/in$i" >> "$OUT/o$i" 2>> "$OUT/e$i" &
  PIDS="$PIDS $!"
done
call() { curl -s -m 10 -X POST -H 'content-type: application/json' --data "$2" "http://127.0.0.1:$((B + $1))"; }
hexn() { x=$(jq -r '.result // "0x0"' 2> /dev/null || :); printf '%d' "${x:-0}" 2> /dev/null || echo 0; }
head_of() { call "$1" '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | hexn; }
nonce_of() { call 3 "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getTransactionCount\",\"params\":[\"0x$1\",\"latest\"]}" | hexn; }
landed() { m=0; for a in $ADDRS; do [ "$(nonce_of $a)" = "$N" ] && m=$((m + 1)); done; echo $m; }
fail=0
check() { if [ "$2" = ok ]; then echo "$1: ok"; else echo "$1: FAIL ${3:-}"; fail=1; fi; }
t0=$(date +%s)
t=0; while [ "$(head_of 3)" -lt 3 ] && [ $t -lt "$W" ]; do sleep 1; t=$((t + 1)); done
j=1
while [ $j -le "$N" ]; do
  e=$((j + CH - 1)); [ $e -le "$N" ] || e=$N
  k=0; PP=""
  for i in $SLOTS; do sed -n "${j},${e}p" "$OUT/raw$k" > "$OUT/c$i"; python3 tests/xe/big_post.py $((B + i)) "$OUT/c$i" "$OUT/a$i" 2 64 & PP="$PP $!"; k=$((k + 1)); done
  for p in $PP; do wait $p || :; done
  j=$((e + 1))
  sleep "$(awk -v m="$FMS" 'BEGIN { printf "%.3f", m / 1000 }')"
done
while [ "$(landed)" != 5 ] && [ $(($(date +%s) - t0)) -lt "$W" ]; do sleep 1; done
h=$(head_of 3); ld=$(landed)
sleep 12
stop
echo "  head $h in $(($(date +%s) - t0))s" >&2
bad=$(cat "$OUT"/o? | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n == "") next; if (n in d && d[n] != $3) bad++; d[n] = $3 } END { print bad + 0 }')
nf=$(cat "$OUT"/o? | awk '$1 == "F"' | wc -l)
[ "$bad" = 0 ] && [ "$nf" -gt 0 ] && r=ok || r=bad
check "digests agree ($nf F lines, head $h)" $r "($bad heights)"
[ "$ld" = 5 ] && r=ok || r=bad
check "every transfer included ($N of each of 5 keys)" $r "($ld of 5 keys at nonce $N)"
nb=0; nx=0; nv=0
for i in $SLOTS; do
  vl=$(grep -ao 'verify ok/invalid/pending [0-9/]*' "$OUT/e$i" | tail -1 | awk '{ print $3 }')
  x=$(grep -c '^X ' "$OUT/o$i" || :)
  nv=$((nv + $(echo "${vl:-0/0/0}" | cut -d/ -f1))); nb=$((nb + $(echo "${vl:-0/1/0}" | cut -d/ -f2))); nx=$((nx + x))
done
[ "$nb" = 0 ] && [ "$nx" = 0 ] && [ "$nv" -gt 0 ] && r=ok || r=bad
check "every proposal verified ($nv verified)" $r "($nb invalid, $nx X lines)"
add() { echo "$1 $2" | awk '{ n = split($1, x, "/"); split($2, y, "/"); o = ""; for (k = 1; k <= n; k++) o = o (k > 1 ? "/" : "") x[k] + y[k]; print o }'; }
sum=0/0/0/0/0/0/0/0/0; s2=0/0/0/0/0/0/0/0/0/0; s3=0/0/0/0/0/0/0/0
for i in $SLOTS; do
  s=$(grep -ao 'bp sent/bytes/in/end/hit/miss/match/mismatch/drop [0-9/]*' "$OUT/e$i" | tail -1 | awk '{ print $3 }')
  q=$(grep -ao 'bp2 ids/full/miss/amb/built/ldbad/unused/c3skip/hello/stx [0-9/]*' "$OUT/e$i" | tail -1 | awk '{ print $3 }')
  echo "  slot $i: bp sent/bytes/in/end/hit/miss/match/mismatch/drop ${s:-none} bp2 ids/full/miss/amb/built/ldbad/unused/c3skip/hello/stx ${q:-none}"
  r3=$(grep -ao 'bp2f late/req/rsp/got/fbad/ftmo/hxr/rqin [0-9/]*' "$OUT/e$i" | tail -1 | awk '{ print $3 }')
  echo "  slot $i: bp2f late/req/rsp/got/fbad/ftmo/hxr/rqin ${r3:-none}"
  sum=$(add "$sum" "${s:-0/0/0/0/0/0/0/0/0}"); s2=$(add "$s2" "${q:-0/0/0/0/0/0/0/0/0/0}"); s3=$(add "$s3" "${r3:-0/0/0/0/0/0/0/0}")
done
h3() { echo "$s3" | cut -d/ -f"$1"; }
f() { echo "$sum" | cut -d/ -f"$1"; }
g() { echo "$s2" | cut -d/ -f"$1"; }
bpt=$(awk -v b="$(f 2)" -v t="$(g 10)" 'BEGIN { if (t > 0) printf "%.2f", b / t; else print "n/a" }')
echo "  total: bp sent/bytes/in/end/hit/miss/match/mismatch/drop $sum bp2 ids/full/miss/amb/built/ldbad/unused/c3skip/hello/stx $s2 bp2f late/req/rsp/got/fbad/ftmo/hxr/rqin $s3; part bytes per transaction sent $bpt"
[ -z "${LOGS:-}" ] || { mkdir -p "$LOGS"; cp "$OUT"/o? "$OUT"/e? "$LOGS"/ 2> /dev/null || :; }
[ "$(g 1)" -gt 0 ] && [ "$(g 5)" -gt 0 ] && [ "$(g 6)" = 0 ] && [ "$(g 9)" -gt 0 ] && r=ok || r=bad
check "ids received $(g 1), blocks rebuilt $(g 5), list digests differing $(g 6), HELLOs $(g 9)" $r
if [ "$C3" = 0 ]; then
  [ "$(g 8)" -gt 0 ] && r=ok || r=bad
  check "channel 3 copies left out $(g 8)" $r
fi
[ "$(h3 7)" -gt 0 ] && r=ok || r=bad
check "streams sent with the seal's hashes $(h3 7)" $r
if [ "$MS" -gt 0 ]; then
  [ "$(h3 2)" -gt 0 ] && [ "$(h3 3)" -gt 0 ] && [ "$(h3 4)" -gt 0 ] && [ "$(h3 8)" -gt 0 ] && r=ok || r=bad
  check "ids taken as missing $(g 3): REQs $(h3 2), RSPs $(h3 3), transactions fetched $(h3 4), REQs answered $(h3 8)" $r
  if [ "$RZ" = 0 ]; then
    [ "$(h3 5)" = 0 ] && r=ok || r=bad
    check "fetched entries bad $(h3 5)" $r
  fi
fi
if [ "$RZ" -gt 0 ]; then
  [ "$(g 7)" -gt 0 ] && [ "$(h3 5)" -gt 0 ] && r=ok || r=bad
  check "streams left unused $(g 7) (entries not held $(h3 5)), their blocks still came" $r
fi
if [ "$FU" -gt 0 ]; then
  [ "$(g 2)" -gt 0 ] && r=ok || r=bad
  check "full entries $(g 2)" $r
fi
[ $fail = 0 ] || [ -z "${KEEP:-}" ] || { mkdir -p "$KEEP"; cp "$OUT"/o? "$OUT"/e? "$KEEP"/ 2> /dev/null || :; }
[ $fail = 0 ] && echo "tlnet bp2: ok" || echo "tlnet bp2: FAIL"
exit $fail

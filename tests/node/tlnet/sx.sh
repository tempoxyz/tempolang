#!/bin/sh
# Streamed verify (node/vt_sx.tl, TL_SX) among tests/node/tlnet's five
# validators (5 of a 7-validator localnet, slots 2..6, from genesis on
# loopback, exactly a quorum) on the disk3 validator (TL_SPLITVAL=1, as the
# AWS harness runs it), block parts in the build ("I 1": node/pr_bp.tl), "G *"
# and each slot's mempool file fed its own test key's pre-signed EIP-1559
# pathUSD transfers (NONCES each, CHUNK more every FEED_MS). Each peer forks
# a child at a stream's part 0 on the block's parent (disk3's store child),
# executes the parts as they come and, when the channel 3 block is the
# stream's, adopts the child's write set, receipts and roots instead of
# executing the block.
#   SX=2 (the default): check mode: every adopted block is undone and
#     executed as before, and its verdict and receipts must equal the
#     child's (the stat line's "sx ... chk_ok/chk_bad").
#   SX=1 with BAD=<n>: adoption for real, and slot 4 is a faulty leader:
#     every n-th block with transactions it seals claims one more gas than it
#     used (TL_BAD_GAS, node/propose.tl pr_badgas), so it is invalid; its
#     stream still ends with its digest. Slot 4 builds no speculative block
#     ("P 0"): its blocks are built when its view starts, so they stream.
# Checks:
#  - the five finalize and agree on every digest, and every transfer is
#    included (with BAD=1 those of the four keys the faulty leader does not
#    feed: its own key's stay out, as without TL_SX);
#  - BAD unset: every proposal verifies (invalid 0, no X line); BAD set:
#    the faulty leader's blocks are rejected (X lines and invalid verdicts
#    above 0), each by the execution after the streamed result was refused
#    ("sx ... mism" above 0: its gas is not the child's), and the rest verify;
#  - children were forked and their results taken: SX=2 chk_ok above 0 and
#    chk_bad 0 (no "SX BAD" line); SX=1 adopt above 0;
#  - the speculative build and the streamed verify take turns at the
#    store's one forked child: a next leader built speculatively on a block
#    it adopted from its stream ("sx ... speca" above 0, node/val_glue.tl
#    vg_spec_run after vt_sx_spec), and spec built/used above 0.
# Prints the sums and, over the adopted blocks' vx lines (sx=1/...), the mean
# adoption, wait, child-after-final-part and child execution times (smoke
# numbers of this host, not a benchmark).
# usage: tests/node/tlnet/sx.sh <tlc>   (from the repository root; needs curl, jq)
# env: TLNET_BIN (the disk3 validator; default built), SX (2), BAD (unset),
#      NONCES (2000), CHUNK (250), FEED_MS (300), WAIT (seconds, 240), PORT
#      (RPC base port, 18980), DT (the V2 datadir tool; default built), PAIRS
#      (2000), KEEP (copy the logs there)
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
if [ -z "$V" ]; then V=$OUT/val; STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh "$TLC" "$V" > "$OUT/build.log" 2>&1 || { tail -n 3 "$OUT/build.log"; echo "tlnet sx: FAIL validator build"; exit 1; }; fi
SXM=${SX:-2}; BADN=${BAD:-}
for x in rt.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl \
  crypto/secp256k1_sign.tl drivers/tx_sign.tl; do cat "$S/$x"; printf '\n\034'; done | "$TLC" build0 > "$OUT/sign"
chmod +x "$OUT/sign"
. "$D/lock.sh"
tlnet_lock
B=${PORT:-18980}; W=${WAIT:-240}; N=${NONCES:-2000}; CH=${CHUNK:-250}; FMS=${FEED_MS:-300}
gzip -dc $D/genesis.json.gz > "$OUT/genesis.json"
SLOTS="2 3 4 5 6"
while read -r i k s; do echo "$k" > "$OUT/key$i"; echo "$s" > "$OUT/share$i"; done < $D/slots.txt
DTL=${DT:-}
if [ -z "$DTL" ]; then DTL=$OUT/datadir_tool; V2=1 sh scripts/harness/build-datadir.sh "$DTL" > "$OUT/dt.log" 2>&1 || { tail -n 3 "$OUT/dt.log"; echo "tlnet sx: FAIL datadir tool build"; exit 1; }; fi
tld() { env TL_DATADIR_V2=1 TL_DATADIR_TOOL="$DTL" bash scripts/harness/tl-datadir "$@"; }
python3 -I tests/store/temposb_gen.py "$OUT/dump.bin" 0x20c0000000000000000000000000000000000000,0x20c0000000000000000000000000000000000001,0xfeec000000000000000000000000000000000000 "${PAIRS:-2000}" --blocks-per-addr 2 --seed 7 > "$OUT/dump.log" 2>&1
tld init-from-binary-dump --chain "$OUT/genesis.json" --datadir "$OUT/dd" "$OUT/dump.bin" > "$OUT/dd.import" 2>&1 || { tail -n 3 "$OUT/dd.import"; echo "tlnet sx: FAIL datadir import"; exit 1; }
rm -f "$OUT/dump.bin"
# the localnet's test keys 0..4 (tests/node/tlnet/rpc.sh) and their addresses
KEYS="ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d 5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a 7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6 47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a"
ADDRS="f39fd6e51aad88f6f4ce6ab8827279cfffb92266 70997970c51812dc3a010c7d01b50e0d17dc79c8 3c44cdddb6a900fa2b585dd299e03d12fa4293bc 90f79bf6eb2c4f870365e785982e1f101e93b906 15d34aaf54267db7d7c367839aaf71a00a2c6a65"
P=20c0000000000000000000000000000000000000
A1=70997970c51812dc3a010c7d01b50e0d17dc79c8
k=0
for key in $KEYS; do
  j=0; while [ $j -lt "$N" ]; do printf 'E %s 1337 %d 1000000000 40000000000 300000 %s 0 a9059cbb000000000000000000000000%s%064x\n' "$key" $j $P $A1 $((j + 1)); j=$((j + 1)); done | "$OUT/sign" > "$OUT/raw$k"
  [ "$(grep -c '^0x' "$OUT/raw$k")" = "$N" ] || { echo "tlnet sx: FAIL signing key $k"; exit 1; }
  k=$((k + 1))
done
for i in $SLOTS; do
  : > "$OUT/m$i"
  cp -a "$OUT/dd" "$OUT/dd$i"; J=$(tld run-dir --datadir "$OUT/dd$i")/journal
  { echo "M $OUT/m$i"; echo "H $((B + i))"; echo "U 1"; echo "I 1"; echo "G *"; tld node-input --datadir "$OUT/dd$i"; } > "$OUT/in$i"
  XB=""; [ -z "$BADN" ] || [ "$i" != 4 ] || { XB="TL_BAD_GAS=$BADN"; echo "P 0" >> "$OUT/in$i"; }
  # shellcheck disable=SC2086
  env TL_SPLITVAL=1 TL_GOSSIP_DEEP=0 TL_SX=$SXM $XB "$V" "8${i}00" "$(cat "$OUT/key$i")" "$OUT/share$i" "$OUT/genesis.json" 1000 "$J" 2000 0 < "$OUT/in$i" >> "$OUT/o$i" 2>> "$OUT/e$i" &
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
  k=0
  for i in $SLOTS; do sed -n "${j},${e}p" "$OUT/raw$k" | sed 's/^/T /' >> "$OUT/m$i"; k=$((k + 1)); done
  j=$((e + 1))
  sleep "$(awk -v m="$FMS" 'BEGIN { printf "%.3f", m / 1000 }')"
done
# a leader whose every block is invalid (BAD=1) keeps its own key's
# transfers out (the same with TL_SX=0): the other four keys' land
LT=5; [ -z "$BADN" ] || LT=4
while [ "$(landed)" -lt "$LT" ] && [ $(($(date +%s) - t0)) -lt "$W" ]; do sleep 1; done
h=$(head_of 3); ld=$(landed)
# a stats line comes every 10 s, on finalizations (node/val_glue.tl vg_stats)
sleep 12
stop
echo "  head $h in $(($(date +%s) - t0))s" >&2
bad=$(cat "$OUT"/o? | awk '$1 == "F" { n = ""; for (i = 4; i <= NF; i++) if ($i ~ /^n=/) n = substr($i, 3); if (n == "") next; if (n in d && d[n] != $3) bad++; d[n] = $3 } END { print bad + 0 }')
nf=$(cat "$OUT"/o? | awk '$1 == "F"' | wc -l)
[ "$bad" = 0 ] && [ "$nf" -gt 0 ] && r=ok || r=bad
check "digests agree ($nf F lines, head $h)" $r "($bad heights)"
[ "$ld" -ge "$LT" ] && r=ok || r=bad
check "every transfer included ($N of each of $LT keys)" $r "($ld of 5 keys at nonce $N)"
# the last stats line's sx and spec fields of each slot, summed
add() { echo "$1 $2" | awk '{ n = split($1, x, "/"); split($2, y, "/"); o = ""; for (k = 1; k <= n; k++) o = o (k > 1 ? "/" : "") x[k] + y[k]; print o }'; }
nb=0; nx=0; nv=0; sx=0/0/0/0/0/0/0/0/0/0/0/0/0/0/0/0; sp=0/0
for i in $SLOTS; do
  vl=$(grep -ao 'verify ok/invalid/pending [0-9/]*' "$OUT/e$i" | tail -1 | awk '{ print $3 }')
  x=$(grep -c '^X ' "$OUT/o$i" || :)
  nv=$((nv + $(echo "${vl:-0/0/0}" | cut -d/ -f1))); nb=$((nb + $(echo "${vl:-0/1/0}" | cut -d/ -f2))); nx=$((nx + x))
  l=$(grep -ao 'sx fork/ref/abort/adopt/fail/mism/late/wait/hint/vsw/nohint/chk_ok/chk_bad/why/specw/speca [0-9/]*' "$OUT/e$i" | tail -1 | awk '{ print $3 }')
  [ -z "$l" ] || sx=$(add "$sx" "$l")
  s2=$(grep -ao 'spec built/used [0-9/]*' "$OUT/e$i" | tail -1 | awk '{ print $3 }')
  [ -z "$s2" ] || sp=$(add "$sp" "$s2")
done
f() { echo "$sx" | cut -d/ -f"$1"; }
echo "  sx fork/ref/abort/adopt/fail/mism/late/wait/hint/vsw/nohint/chk_ok/chk_bad/why/specw/speca $sx; spec built/used $sp"
if [ -z "$BADN" ]; then
  [ "$nb" = 0 ] && [ "$nx" = 0 ] && [ "$nv" -gt 0 ] && r=ok || r=bad
  check "every proposal verified ($nv verified)" $r "($nb invalid, $nx X lines)"
else
  [ "$nx" -gt 0 ] && [ "$nb" -gt 0 ] && [ "$(f 6)" -gt 0 ] && [ "$nv" -gt 0 ] && r=ok || r=bad
  check "the faulty leader's blocks rejected after the streamed result was refused ($nx X lines, $nb invalid, $(f 6) refused, $nv verified)" $r
fi
nsb=$(cat "$OUT"/o? | grep -ac '^SX BAD' || :)
if [ "$SXM" = 2 ]; then
  [ "$(f 1)" -gt 0 ] && [ "$(f 12)" -gt 0 ] && [ "$(f 13)" = 0 ] && [ "$nsb" = 0 ] && r=ok || r=bad
  check "streamed results equal the execution's ($(f 1) children, $(f 12) checked equal, $(f 13) not)" $r "($nsb SX BAD lines)"
else
  [ "$(f 1)" -gt 0 ] && [ "$(f 4)" -gt 0 ] && r=ok || r=bad
  check "streamed results adopted ($(f 1) children, $(f 4) adopted)" $r
fi
[ "$(f 16)" -gt 0 ] && [ "$(echo "$sp" | cut -d/ -f1)" -gt 0 ] && r=ok || r=bad
check "speculative builds on adopted parents ($(f 16), waited $(f 15); spec built/used $sp)" $r
cat "$OUT"/o? | grep -a 'node: vx [0-9]' | grep -ao ' sx=1/[0-9/]*' | awk -F'[=/]' '{ c++; a += $3; w += $4; e += $5; x += $6 } END { if (c) printf "  adopted %d blocks: apply %.1f ms, wait %.1f ms, child result %.1f ms after the final part, child execution %.1f ms (means)\n", c, a / c / 1000, w / c / 1000, e / c / 1000, x / c / 1000 }'
[ $fail = 0 ] || [ -z "${KEEP:-}" ] || { mkdir -p "$KEEP"; cp "$OUT"/o? "$OUT"/e? "$KEEP"/ 2> /dev/null || :; }
[ $fail = 0 ] && echo "tlnet sx: ok" || echo "tlnet sx: FAIL"
exit $fail

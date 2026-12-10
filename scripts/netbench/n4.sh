#!/usr/bin/env bash
# n4.sh: a 4-validator xe network on loopback, one box, each validator on its
# own 24 cores (cores 0-95), fed hot 0x76 expiring-nonce TIP-20 transfers
# (drivers/node_load.tl kind 8) through every validator's mempool file at
# RATE tx/s for SECS s, signed on cores 96+ before the feed starts.
# Inputs (PREP, made here when missing): tests/xe/multi.sh's genesis, keys
# and shares, with the gas limit at GAS (0xee6b2800, 4G). Per-validator logs
# in $W/validator-<i>/tempo-node.log (scripts/netbench/stages.py, heights.py),
# validator 0's block store kept as $W/keep.blocks (n4_replay.sh).
#
# The expiring-nonce ring holds 3M entries (adm_fast.tl AF_RING_CAP, the
# precompile's capacity) and a slot frees only once its valid_before has
# passed. Signing every transfer with valid_before 90 s after signing caps a
# run at 3M included transfers, whatever its rate. VW=<s> (default 20)
# instead signs each transfer as if at the moment it is fed (the feed starts
# at a fixed time, LEAD s after signing starts) and valid for VW s, so
# slots free as the run goes and the ring never fills below ~3M / VW tx/s.
# VW=0: the old way (valid for VALID s, default 90, from signing).
#
# usage: W=<dir> VAL=<xe validator ELF> bash scripts/netbench/n4.sh
# VAL built as the bench builds xe (r3's roots linked):
#   STATE_FILES=xe FULL_R3=1 sh scripts/node-devnet/build-validator.sh seed/tlc VAL
# build-validator.sh links r3 by default only for STATE_FILES=full; an xe
# ELF without it ignores TL_FULL_R3=1 and roots inline on its consensus
# thread (n4, 23k-transaction blocks: the leader's root wait ~85 ms against
# ~8 ms with r3, 73.0k tx/s against 119.9k), so a VAL_ENV with TL_FULL_R3=1
# refuses such an ELF unless ROOT_INLINE=1.
# env: RATE (280000), SECS (30), TAIL (15), VAL_ENV (TL_XE=3 TL_XE_MULTI=1
#      TL_SVER=1 TL_RX3=1 TL_FULL_R3=1 TL_STAGES=1), VAL_K (a build deadline,
#      the node input's "K <ms>"), VW (20), LEAD (75), VALID (90), PREP
#      (/data/storage/n4prep), GAS (0xee6b2800)
set -uo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
PREP=${PREP:-/data/storage/n4prep}; VAL=${VAL:?}; W=${W:?}
RATE=${RATE:-280000}; SECS=${SECS:-30}; VW=${VW:-20}; B=19480
VAL_ENV=${VAL_ENV:-TL_XE=3 TL_XE_MULTI=1 TL_SVER=1 TL_RX3=1 TL_FULL_R3=1 TL_STAGES=1}
# r3 linked: store/state_r3.tl's knob names are in the ELF (state_r3_none.tl has none)
case " $VAL_ENV " in *" TL_FULL_R3=1 "*)
  [ "${ROOT_INLINE:-0}" = 1 ] || grep -aq 'TL_FULL_R3_W=' "$VAL" || { echo "n4: refused: $VAL has no r3 (built without FULL_R3=1), so TL_FULL_R3=1 would root inline; rebuild with STATE_FILES=xe FULL_R3=1, or ROOT_INLINE=1 to measure inline roots on purpose" >&2; exit 2; } ;;
esac
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001
if [ ! -s "$PREP/keys.all" ]; then
  mkdir -p "$PREP"
  one() { local o=$1; shift; for x in "$@"; do cat "$R/src-tl/$x"; printf '\n\034'; done | "$R/seed/tlc" build0 > "$o" && chmod +x "$o"; }
  one "$PREP/keys" rt.tl lib/os.tl sys.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl crypto/ecrecover.tl drivers/node_keys.tl
  one "$PREP/load" rt.tl lib/os.tl node/hex.tl crypto/keccak.tl crypto/keccak_f.tl crypto/sha256.tl crypto/secp256k1.tl crypto/secp256k1_sign.tl drivers/node_load.tl
  X=$(awk '$1 == "X" { print $2 }' "$R/tests/xe/multi4.txt")
  gzip -dc "$R/tests/node/pipe_devnet/genesis.json.gz" | jq --arg x "$X" --arg g "${GAS:-0xee6b2800}" '.extraData = $x | .gasLimit = $g' > "$PREP/genesis.json"
  sh "$R/src-tl/node/genesis.sh" "$PREP/genesis.json" - > "$PREP/g.lines"
  while read -r t i k s; do [ "$t" = S ] || continue; echo "$k" > "$PREP/key$i"; echo "$s" > "$PREP/share$i"; done < "$R/tests/xe/multi4.txt"
  "$PREP/keys" 0 1000 | awk '{ $4 = 1; print }' > "$PREP/keys.all"
fi
rm -rf "$W"; mkdir -p "$W/sig"
for f in genesis.json g.lines keys.all load; do cp "$PREP/$f" "$W/"; done
for i in 2 3 4 5; do cp "$PREP/key$i" "$PREP/share$i" "$W/"; done
cd "$W" || exit 1
q=0
for i in 2 3 4 5; do
  : > m$i
  { echo "M $W/m$i"; echo "H $((B + i))"; echo "G *"; [ -z "${VAL_K:-}" ] || echo "K $VAL_K"; echo "U 1"; cat g.lines; } > in$i
  c0=$((q * 24)); c1=$((c0 + 23))
  # shellcheck disable=SC2086
  setsid -f taskset -c $c0-$c1 env $VAL_ENV "$VAL" "8${i}00" "$(cat key$i)" share$i genesis.json 100000 j$i 2000 0 < in$i > o$i 2> e$i
  q=$((q + 1))
done
rpc() { curl -sf -m 10 -X POST -H 'content-type: application/json' --data-binary @- "http://127.0.0.1:$1"; }
head_of() { local h; h=$(printf '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' | rpc $((B + $1)) | jq -r '.result // empty' 2> /dev/null); [ -n "$h" ] && echo $((h)) || echo 0; }
for _ in $(seq 1 240); do [ "$(head_of 2)" -ge 2 ] && [ "$(head_of 5)" -ge 2 ] && break; sleep 0.5; done
echo "n4: started, heads $(head_of 2) $(head_of 5)"
N=$((RATE * SECS)); J=96; per=$(( (N + J - 1) / J ))
t0=$(date +%s); TF=$(( t0 + ${LEAD:-75} ))
for j in $(seq 0 $((J - 1))); do
  # the feed takes sig/s0 first: s<j> goes out about j * SECS / J s in
  if [ "$VW" != 0 ]; then now=$(( TF + j * SECS / J )); vs=$VW; else now=$(date +%s); vs=${VALID:-90}; fi
  { echo "C 1337 40000000000 300000 $now $per $(( 1000000 * (j + 1) )) $vs 0 0 0 0 0 0 $P1 $P0 0 0 1"; cat keys.all; } |
    taskset -c $((96 + j)) ./load | awk '$1 == "X" { print "T", $4 }' > sig/s$j &
done
wait
echo "n4: signed $(cat sig/s* | wc -l) in $(( $(date +%s) - t0 )) s"
cat sig/s* | split -l $((RATE / 10)) -d -a 4 - sig/f
if [ "$VW" != 0 ]; then
  [ "$(date +%s)" -le "$TF" ] || echo "n4: signing ran past LEAD ($(( $(date +%s) - TF )) s late): raise LEAD"
  while [ "$(date +%s)" -lt "$TF" ]; do sleep 0.2; done
fi
h0=$(head_of 2); ts=$(date +%s%3N)
k=0
for f in sig/f*; do
  for i in 2 3 4 5; do cat "$f" >> m$i; done
  k=$((k + 1)); nx=$((ts + k * 100)); now=$(date +%s%3N)
  [ $nx -le "$now" ] || sleep "$(awk -v d=$((nx - now)) 'BEGIN { printf "%.3f", d / 1000 }')"
done
echo "n4: fed $k slices in $(( $(date +%s%3N) - ts )) ms from height $h0"
sleep "${TAIL:-15}"
echo "n4: heads $(head_of 2) $(head_of 3) $(head_of 4) $(head_of 5)"
for p in $(pgrep -x "$(basename "$VAL")"); do kill -9 "$p" 2> /dev/null; done
for i in 2 3 4 5; do v=$((i - 2)); mkdir -p validator-$v; { echo 'Started tempo-node.service'; cat o$i e$i; } > validator-$v/tempo-node.log; done
cp j2.blocks keep.blocks 2> /dev/null; rm -rf sig j? m?

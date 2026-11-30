#!/bin/bash
# tests/xe/raw.sh's calls (tests/node/pipe_devnet/run.sh LONE_HOOK): to the
# lone validator's RPC on port $1, transactions whose raw bytes do not fit
# the cell xe keeps for the hot shape (512 bytes: xe_adm.tl XAD_RAWC,
# xe_src.tl XSV_RAWC), each signed with cast (Foundry) by a sender the
# genesis funds, sent with eth_sendRawTransaction, and waited for until a
# block includes it (its receipt, status 1):
#   mid     an EIP-1559 call with calldata, about 600 bytes (the big store's
#           2 KiB class)
#   deploy  an EIP-1559 contract creation, about 1.1 KB (its init code
#           returns a 1,024-byte runtime, read back with eth_getCode)
#   data3k  an EIP-1559 call with 3,000 bytes of calldata (16 KiB class)
#   data40k an EIP-1559 call with 40,000 bytes of calldata (128 KiB class)
#   p256    a Tempo 0x76 with four TIP-20 transfers signed by a P-256 key
#           (signature type 0x01), about 560 bytes (tests/xe/raw_p256.py)
#   webauthn  a 0x76 with two transfers and a WebAuthn signature (type
#           0x02: authenticatorData and clientDataJSON), about 530 bytes;
#           each P-256 sender funded with pathUSD first, and its receipt's
#           from must be its address (keccak256(x || y)[12..])
#   k1memo4 a 0x76 from a secp256k1 sender with four TIP-20
#           transferWithMemo calls, about 620 bytes
#   k1x17   a 0x76 from a secp256k1 sender with 17 TIP-20 transfers (a
#           multi-call setup transaction), about 1.6 KB
# then a second round of each kind from other senders (the P-256 ones
# again, on their next nonce), after the first round's blocks. Each answer is one line in $2.ans; "<name> <bytes> <block>
# <status> <contract> <from>" per included transaction in $2.landed; failures in
# $2.hookerr, one line each (no call's failure ends the script early; the
# landing wait gives up after RAW_WAIT (240) s without a new receipt).
# usage: raw_send.sh <rpc port> <prefix> <node_keys> <node_load> [validator pid]
set -u
PORT=$1; PFX=$2; KEYS=$3; VPID=${5:-}
WAIT=${RAW_WAIT:-240}
: > "$PFX.hookerr"; : > "$PFX.ans"; : > "$PFX.landed"; : > "$PFX.sent"
err() { echo "raw_send: $*" >> "$PFX.hookerr"; echo "raw_send: FAIL $*" >&2; }
alive() { [ -z "$VPID" ] || kill -0 "$VPID" 2> /dev/null; }
command -v cast > /dev/null || { err "cast (Foundry) not found"; exit 1; }
rpc() { curl -s -m 60 -X POST -H 'content-type: application/json' --data-binary "@-" "http://127.0.0.1:$PORT" 2> /dev/null || :; }
call() { printf '{"jsonrpc":"2.0","id":1,"method":"%s","params":%s}' "$1" "$2" | rpc; }
# n bytes of calldata, none zero, from seed s: hex without 0x
data() { awk -v n="$1" -v s="$2" 'BEGIN { x = s; for (i = 0; i < n; i++) { x = (x * 1103515245 + 12345) % 2147483648; printf "%02x", 1 + int(x / 65536) % 255 } }'; }
"$KEYS" 900 14 > "$PFX.keys"
P0=0x20c0000000000000000000000000000000000000   # pathUSD: the calls' token and the fee token
PY=$(cd "$(dirname "$0")" && pwd)/raw_p256.py
PA=$(python3 -I "$PY" addr p); WA=$(python3 -I "$PY" addr w)
[ -n "$PA" ] && [ -n "$WA" ] || { err "raw_p256.py gave no address"; exit 1; }
key() { sed -n "$(( $1 + 1 ))p" "$PFX.keys" | awk '{ print "0x" $2 }'; }
addr() { sed -n "$(( $1 + 1 ))p" "$PFX.keys" | awk '{ print "0x" $3 }'; }
nonceof() { call eth_getTransactionCount "[\"$1\",\"latest\"]" | jq -r '.result // empty' 2> /dev/null; }
nonce() { nonceof "$(addr "$1")"; }
# init code returning a 1,024-byte runtime (1,023 JUMPDESTs, then STOP):
# PUSH2 0x0400 DUP1 PUSH1 0x0c PUSH1 0 CODECOPY PUSH1 0 RETURN, then it
RT=$(printf '5b%.0s' $(seq 1023))00
INIT=0x61040080600c6000396000f3$RT
sign() { # sign <kind> <sender> <round>: its raw hex on stdout
  local nm=$1 s=$2 r=$3 n to k pa
  case $nm in
    p256|webauthn)
      pa=$PA; [ "$nm" = p256 ] || pa=$WA
      n=$(nonceof "$pa"); [ -n "$n" ] || { echo "no nonce for $pa" >&2; return 1; }
      if [ "$nm" = p256 ]; then set -- p 4; else set -- w 2; fi
      python3 -I "$PY" tx "$1" "$nm" 1337 "$((n))" 3000000 40000000000 "$P0" "$P0" "$(addr "$s")" "$2"
      return ;;
    k1memo4|k1x17)
      n=$(nonce "$s"); [ -n "$n" ] || { echo "no nonce for sender $s" >&2; return 1; }
      if [ "$nm" = k1memo4 ]; then set -- k1memo 4; else set -- k1 17; fi
      python3 -I "$PY" tx "$(key "$s")" "$1" 1337 "$((n))" 6000000 40000000000 "$P0" "$P0" "$(addr $(( (s + 1) % 8 )))" "$2"
      return ;;
    fund*)
      n=$(nonce "$s"); [ -n "$n" ] || { echo "no nonce for sender $s" >&2; return 1; }
      pa=$PA; [ "$nm" = fundp ] || pa=$WA
      cast mktx --private-key "$(key "$s")" --chain 1337 --nonce "$n" --gas-price 40000000000 --priority-gas-price 0 --gas-limit 600000 "$P0" "transfer(address,uint256)" "$pa" 1000000000
      return ;;
  esac
  n=$(nonce "$s"); [ -n "$n" ] || { echo "no nonce for sender $s" >&2; return 1; }
  to=$(addr $(( (s + 1) % 8 ))); k=$(key "$s")
  set -- --private-key "$k" --chain 1337 --nonce "$n" --gas-price 40000000000 --priority-gas-price 0
  case $nm in
    mid) cast mktx "$@" --gas-limit 400000 "$to" "0x$(data 490 "$s$r")" ;;
    deploy) cast mktx "$@" --gas-limit 8000000 --create "$INIT" ;;
    data3k) cast mktx "$@" --gas-limit 1000000 "$to" "0x$(data 3000 "$s$r")" ;;
    data40k) cast mktx "$@" --gas-limit 4000000 "$to" "0x$(data 40000 "$s$r")" ;;
  esac
}
round() { # round <r> <kinds>: one of each kind, from senders 0..3 (round 1) or 4..7 (round 2), the secp256k1 0x76 ones from 10 and 11 (round 1) or 12 and 13 (round 2); fund from 8 and 9
  local r=$1 i=0 nm s raw a h len kinds=$2
  for nm in $kinds; do
    s=$(( (r - 1) * 4 + i % 4 )); i=$((i + 1))
    case $nm in fundp) s=8 ;; fundw) s=9 ;; k1memo4) s=$((8 + 2 * r)) ;; k1x17) s=$((9 + 2 * r)) ;; esac
    raw=$(sign "$nm" "$s" "$r" 2> "$PFX.cast.err") || { err "$nm round $r: signing failed: $(head -c 200 "$PFX.cast.err")"; continue; }
    case $raw in 0x*) ;; *) err "$nm round $r: cast printed no transaction: $(head -c 200 "$PFX.cast.err")"; continue ;; esac
    len=$(( (${#raw} - 2) / 2 ))
    case $nm in fund*) ;; *) [ "$len" -gt 512 ] || err "$nm round $r: only $len bytes (want over 512)" ;; esac
    a=$(call eth_sendRawTransaction "[\"$raw\"]")
    echo "$nm.$r $len $a" >> "$PFX.ans"
    h=$(echo "$a" | jq -r '.result // empty' 2> /dev/null)
    if [ -z "$h" ]; then
      alive || { err "the validator (pid $VPID) exited"; exit 1; }
      err "$nm round $r ($len bytes): not admitted: $(echo "$a" | head -c 200)"; continue
    fi
    echo "$nm.$r $len $h" >> "$PFX.sent"
    echo "raw_send: sent $nm.$r: $len bytes, $h"
  done
}
land() { # every sent one's receipt, giving up after WAIT s without a new one
  local last got want nm len h r st bn
  want=$(wc -l < "$PFX.sent"); last=$(date +%s)
  while :; do
    got=0; : > "$PFX.landed.tmp"
    while read -r nm len h; do
      r=$(call eth_getTransactionReceipt "[\"$h\"]")
      bn=$(echo "$r" | jq -r '.result.blockNumber // empty' 2> /dev/null)
      [ -n "$bn" ] || continue
      got=$((got + 1))
      st=$(echo "$r" | jq -r '.result.status // empty' 2> /dev/null)
      echo "$nm $len $((bn)) $st $(echo "$r" | jq -r '.result.contractAddress // "-"' 2> /dev/null) $(echo "$r" | jq -r '.result.from // "-"' 2> /dev/null)" >> "$PFX.landed.tmp"
    done < "$PFX.sent"
    if [ "$got" -gt "$(wc -l < "$PFX.landed")" ]; then last=$(date +%s); fi
    mv "$PFX.landed.tmp" "$PFX.landed"
    [ "$got" -lt "$want" ] || return 0
    alive || { err "the validator (pid $VPID) exited"; exit 1; }
    [ $(( $(date +%s) - last )) -lt "$WAIT" ] || { err "$((want - got)) of $want sent got no receipt in $WAIT s: $(cut -d' ' -f1 "$PFX.sent" | grep -vxF -f <(cut -d' ' -f1 "$PFX.landed") | tr '\n' ' ')"; return 1; }
    sleep 0.5
  done
}
K="mid deploy data3k data40k p256 webauthn k1memo4 k1x17"
round 0 "fundp fundw"
land
round 1 "$K"
land
round 2 "$K"
land
n=$(wc -l < "$PFX.landed"); s=$(wc -l < "$PFX.sent")
[ "$s" = 18 ] || err "sent $s of 18"
while read -r nm len bn st ca fr; do
  [ "$st" = 0x1 ] || err "$nm ($len bytes) in block $bn: status $st"
  echo "raw_send: ok   $nm: $len bytes, included in block $bn (status $st)"
  case $nm in
  p256*|webauthn*)
    pa=$PA; case $nm in webauthn*) pa=$WA ;; esac
    if [ "$fr" = "$pa" ]; then echo "raw_send: ok   $nm: from its P-256 key's address $pa"; else err "$nm: from $fr, not the P-256 key's address $pa"; fi ;;
  deploy*)
    c=$(call eth_getCode "[\"$ca\",\"latest\"]" | jq -r '.result // empty' 2> /dev/null)
    if [ "$c" = "0x$RT" ]; then echo "raw_send: ok   $nm: its 1,024-byte runtime at $ca"; else err "$nm: the code at $ca is ${#c} hex chars, not the runtime"; fi ;;
  esac
done < "$PFX.landed"
[ -s "$PFX.hookerr" ] && exit 1
echo "raw_send: ok   all $n included"

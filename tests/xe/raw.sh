#!/bin/bash
# Transactions over the hot shape's 512-byte cell through xe's pipeline
# (xe_src.tl's big store): a lone STATE_FILES=xe validator (tests/node/
# pipe_devnet step 1 on its one-validator genesis, nothing fed from the
# node input: NOFEED=1) takes eth_sendRawTransaction calls over HTTP
# (tests/xe/raw_send.sh, the LONE_HOOK): an EIP-1559 call of about 600
# bytes, a contract deployment (about 1.1 KB), 3,000 and 40,000 bytes of
# calldata, and Tempo 0x76 transactions signed by P-256 keys (a P256 and a
# WebAuthn signature, tests/xe/raw_p256.py) and by secp256k1 senders
# (four transferWithMemo calls, about 620 bytes; 17 transfers, about 1.6
# KB: the multi-call setup shape), twice each, and every one must
# get a receipt (status 1; the deployed runtime read back; the P-256 ones
# from their keys' addresses); then the full validator (REF,
# STATE_FILES=full) imports the chain with every root checked (pipe_devnet
# step 2). Arms: xe's intake with admission in its own process
# (TL_XE_SRC=1, the default process layout), the same with TL_XE=3's
# kernel and r3's roots (TL_FULL_R3=1: the scoreboard arm), admission in
# the consensus process (TL_XE_ADM_PROC=0), and today's intake with the
# pipeline on the v0 feed (no TL_XE_SRC). Each arm also checks the alert:
# its XP lines name the big raws stored (bigraw=, at least the 16 sent) and
# none never proposable (unprop=0), and with xe's intake admission's stats
# line counts none left to the mempool (mp/big/fp's big 0).
# usage: bash tests/xe/raw.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), W (work dir, kept
#        with KEEP=1 or on failure), ARMS (the arms' names: adm x3 admc v0)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_raw.XXXXXX")}
mkdir -p "$W"
ARMS=${ARMS:-adm x3 admc v0}
command -v cast > /dev/null || { echo "xe_raw: FAIL needs cast (Foundry) to sign the transactions"; exit 1; }
python3 -c 'import cryptography' 2> /dev/null || { echo "xe_raw: FAIL needs python3's cryptography (P-256 signatures)"; exit 1; }
t0=$(date +%s)
build() { # build <state> <out>
  STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_raw: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
# a free port base: six consecutive ports nothing listens on (ss), from a
# spot that differs run to run
freebase() {
  local b n=0
  b=$(( 20000 + (($$ * 7919 + 10#$(date +%s%N | cut -c10-15)) % 3000) * 10 ))
  while [ $n -lt 300 ]; do
    if ! ss -Htln 2> /dev/null | awk '{ print $4 }' | sed 's/.*://' | grep -qx "$b\|$((b + 1))\|$((b + 2))\|$((b + 3))\|$((b + 4))\|$((b + 5))"; then echo "$b"; return; fi
    b=$((b + 10)); [ $b -lt 50000 ] || b=20000; n=$((n + 1))
  done
  echo "$b"
}
PD=
killtree() { local c; for c in $(pgrep -P "$1" 2> /dev/null); do killtree "$c"; done; kill -TERM "$1" 2> /dev/null; }
trap '[ -z "$PD" ] || { killtree "$PD"; wait "$PD" 2> /dev/null; }' EXIT
trap 'exit 1' INT TERM HUP
fail=0
for a in $ARMS; do
  case $a in
    adm) e="TL_XE_SRC=1" ;;
    x3) e="TL_XE_SRC=1 TL_XE=3 TL_FULL_R3=1" ;;
    admc) e="TL_XE_SRC=1 TL_XE_ADM_PROC=0" ;;
    v0) e="" ;;
    *) echo "xe_raw: FAIL unknown arm $a"; fail=1; continue ;;
  esac
  b=$(freebase)
  VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=${RAW_TIMEOUT:-600} \
  KEEP=1 W=$W/$a VAL=$VAL REF=$REF VAL_STATE=full STEPS="1 2" VAL_ENV="$e" ACCOUNTS=20 PER=1 EXP=0 NOFEED=1 \
    LONE_HOOK=tests/xe/raw_send.sh bash tests/node/pipe_devnet/run.sh > "$W/$a.log" 2>&1 &
  PD=$!
  wait "$PD" || :
  PD=
  grep -E '^raw_send: ok   ' "$W/$a.log" | sed "s/^/xe_raw: $a: /" || :
  bad() { echo "xe_raw: FAIL $a ($e): $*"; fail=1; }
  grep -q '^pipe_devnet: ok' "$W/$a.log" || bad "pipe_devnet: $(grep '^FAIL' "$W/$a.log" | head -n 3 | tr '\n' ' ')"
  [ ! -s "$W/$a/lone.hookerr" ] || bad "raw_send.sh: $(head -n 3 "$W/$a/lone.hookerr" | tr '\n' ' ')"
  grep -q '^raw_send: ok   all 18 included' "$W/$a.log" || bad "raw_send.sh did not see all 18 included"
  grep -q 'REF imported its rpc chain' "$W/$a.log" && echo "xe_raw: $a: $(grep -o 'REF imported its rpc chain[^(]*' "$W/$a.log" | head -n 1): ok" || bad "REF did not import its chain"
  # the alert on the XP lines: raws stored in the big store, none never proposable
  xb=$(awk '$1 == "XP" { for (i = 4; i <= NF; i++) if ($i ~ /^bigraw=/) v = substr($i, 8) } END { print v + 0 }' "$W/$a/lone.out" 2> /dev/null || echo 0)
  xu=$(awk '$1 == "XP" { for (i = 4; i <= NF; i++) if ($i ~ /^unprop=/ && substr($i, 8) + 0 > m) m = substr($i, 8) + 0 } END { print m + 0 }' "$W/$a/lone.out" 2> /dev/null || echo 0)
  [ "$xb" -ge 16 ] && [ "$xu" = 0 ] && echo "xe_raw: $a: XP bigraw=$xb, unprop=0: ok" || bad "XP lines: bigraw=$xb (want >= 16), unprop=$xu (want 0)"
  if [ -n "$e" ]; then
    xst=$(cat "$W/$a/lone.out" "$W/$a/lone.err" 2> /dev/null | grep 'node: xin in/adm' | tail -n 1 || :)
    big=$(echo "$xst" | sed -n 's|.* mp/big/fp [0-9]*/\([0-9]*\)/.*|\1|p')
    br=$(echo "$xst" | sed -n 's|.* bigraw \([0-9]*\)/.*|\1|p')
    [ "${big:-x}" = 0 ] && [ "${br:-0}" -ge 16 ] && echo "xe_raw: $a: admission's stats line: none left to the mempool, $br big raws: ok" || bad "stats line: big ${big:-?} (want 0), bigraw ${br:-?} (want >= 16): $xst"
  fi
done
echo "xe_raw: $(( $(date +%s) - t0 )) s"
if [ $fail = 0 ]; then echo "xe_raw: ok ($ARMS)"; [ -n "${KEEP:-}" ] || rm -rf "$W"; else echo "xe_raw: FAIL (work dir $W)"; exit 1; fi

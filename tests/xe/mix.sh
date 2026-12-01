#!/bin/bash
# xe intake under a mixed load (src-tl/xe/xe_in.tl, docs/engine/xe_intake.md
# section 8): hot transfers and general transactions (EIP-1559 TIP-20, 2D
# nonces, fee payers, AlphaUSD fees) sent to a lone STATE_FILES=xe validator
# (tests/node/pipe_devnet step 1, nothing fed from the node input,
# tests/xe/mix_send.sh the hook), in two runs:
#  - share (the default general slots, a long cadence VAL_T so one block
#    takes a burst, the build deadline VAL_K and GAS_LIMIT as tests/xe/big.sh):
#    NG (24,000) general and NH (4,000) hot ones at once, more general ones
#    than the leader's old 16,384 general slots; general's share of what
#    landed up to the block that holds the last hot one is within TOL (2)
#    points of its offered share (the leader pools general records into
#    its slots only, so with too few it lands below that share);
#  - exp (TL_XE_GEN=G, 64: the leader's general slots full of fillers):
#    E (32) general 0x76 transactions on the expiring nonce, valid 4 s, wait
#    in the mempool behind the fillers until a block past their
#    valid_before; then the leader never pools them: its stats line counts
#    them skipped (mexp, at least E), no XP line strikes a transaction
#    (struck=0 on every one: an expired one pooled strikes at execution and
#    is retried for rounds), none lands, every other one lands, and the RPC
#    hold's waiting count (TL_RPC_HOLD set so high it never holds) is 0 on
#    every stats line from the block of the last one landed on, while the
#    skipped ones are still in the mempool (they leave it at MP_TTL_MS).
# usage: bash tests/xe/mix.sh   env: VAL (an xe validator ELF; built when
#        unset), NG, NH, TOL, G, E, VAL_T (6000), W (work dir, kept with
#        KEEP=1 or on failure), ARMS ("share exp")
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_mix.XXXXXX")}
mkdir -p "$W"
NG=${NG:-24000}; NH=${NH:-4000}; TOL=${TOL:-2}; G=${G:-64}; E=${E:-32}; VAL_T=${VAL_T:-6000}
ARMS=${ARMS:-share exp}
MIX_NG=$NG MIX_NH=$NH MIX_G=$G MIX_E=$E; export MIX_NG MIX_NH MIX_G MIX_E
fail=0
if [ -z "${VAL:-}" ]; then
  VAL=$W/val_xe
  STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc "$VAL" > "$VAL.log" 2>&1 || { tail -n 5 "$VAL.log"; echo "xe_mix: FAIL build xe"; exit 1; }
fi
# a free port base: six consecutive ports no TCP socket holds (tests/xe/in.sh's)
freebase() {
  local b n=0 lim
  lim=$(cut -f1 /proc/sys/net/ipv4/ip_local_port_range 2> /dev/null || :)
  lim=$(( ${lim:-32768} - 10 )); [ "$lim" -ge 20100 ] || lim=50000
  b=$(( 20000 + (($$ * 7919 + 10#$(date +%s%N | cut -c10-15)) % ((lim - 20000) / 10)) * 10 ))
  while [ $n -lt 300 ]; do
    if ! awk 'NR > 1 && $2 ~ /:/ { split($2, a, ":"); v = 0; for (i = 1; i <= 4; i++) v = v * 16 + index("0123456789ABCDEF", substr(a[2], i, 1)) - 1; print v }' /proc/net/tcp /proc/net/tcp6 2> /dev/null | grep -qx "$b\|$((b + 1))\|$((b + 2))\|$((b + 3))\|$((b + 4))\|$((b + 5))"; then echo "$b"; return; fi
    b=$((b + 10)); [ $b -lt "$lim" ] || b=20000; n=$((n + 1))
  done
  echo "$b"
}
PD=
killtree() { local c; for c in $(pgrep -P "$1" 2> /dev/null); do killtree "$c"; done; kill -TERM "$1" 2> /dev/null; }
trap '[ -z "$PD" ] || { killtree "$PD"; wait "$PD" 2> /dev/null; }' EXIT
trap 'exit 1' INT TERM HUP
# lone <arm> <validator env> [more run.sh environment]: one pipe_devnet run with the hook in mode <arm>
lone() {
  local a=$1 e=$2 b; shift 2
  b=$(freebase)
  env VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=600 \
    KEEP=1 W=$W/$a VAL=$VAL VAL_STATE=full STEPS=1 VAL_ENV="$e" PER=1 EXP=0 NOFEED=1 VAL_T=$VAL_T MIX_MODE=$a \
    LONE_HOOK=tests/xe/mix_send.sh "$@" bash tests/node/pipe_devnet/run.sh > "$W/$a.log" 2>&1 &
  PD=$!
  wait "$PD" || :
  PD=
  grep -a '^mix_send: ' "$W/$a.log" | sed "s/^/xe_mix: $a: /" || :
  grep -q '^pipe_devnet: ok' "$W/$a.log" && echo "xe_mix: $a: lone run (ports $b..$((b + 5))): ok" || { echo "xe_mix: FAIL $a: lone run: $(grep -a '^FAIL' "$W/$a.log" | head -3 | tr '\n' ' ')"; fail=1; }
  [ ! -s "$W/$a/lone.hookerr" ] || { echo "xe_mix: FAIL $a: mix_send.sh: $(head -n 3 "$W/$a/lone.hookerr" | tr '\n' ' ')"; fail=1; }
}
for arm in $ARMS; do
  P=$W/$arm/lone
  if [ "$arm" = share ]; then
    lone share "TL_XE_SRC=1" VAL_K=3000 GAS_LIMIT=4000000000
    read -r off sh gl ag ah < "$P.mix" 2> /dev/null || off=
    if [ -n "$off" ] && awk -v o="$off" -v s="$sh" -v t="$TOL" 'BEGIN { d = s - o; exit !(d <= t && d >= -t) }'; then
      echo "xe_mix: share: general $sh% of what landed by the last hot one's block, offered $off% (within $TOL points; $gl% of the general landed by then): ok"
    else echo "xe_mix: FAIL share: general ${sh:-?}% of what landed by the last hot one's block, offered ${off:-?}% (want within $TOL points; ${gl:-?}% of the general landed by then)"; fail=1; fi
  else
    lone exp "TL_XE_SRC=1 TL_XE_GEN=$G TL_RPC_HOLD=1000000"
    read -r got ge nl nb < "$P.mix" 2> /dev/null || got=
    st=$(cat "$P.out" "$P.err" 2> /dev/null | grep -a 'node: xin in/adm' | tail -n 1 || :)
    mx=$(echo "$st" | sed -n 's|.* mexp \([0-9]*\)/\([0-9]*\).*|\1 \2|p')
    sk=${mx% *}; lv=${mx#* }
    xs=$(cat "$P.out" "$P.err" 2> /dev/null | grep -a '^XP ' | sed -n 's|.* struck=\([0-9]*\).*|\1|p' | awk '{ s += $1 } END { print s + 0 }')
    echo "xe_mix: exp: the last stats line: ${st:-none}"
    [ -n "$sk" ] && [ "$sk" -ge "$E" ] && echo "xe_mix: exp: the leader skipped $sk expired mempool entries (mexp, $lv still in the mempool), at least E $E: ok" || { echo "xe_mix: FAIL exp: expired mempool entries skipped: ${sk:-no mexp field} (want at least $E)"; fail=1; }
    [ "$xs" = 0 ] && echo "xe_mix: exp: no transaction struck at execution (XP struck=0): ok" || { echo "xe_mix: FAIL exp: $xs struck at execution (XP lines' struck=)"; fail=1; }
    [ -n "$got" ] && [ "${ge:-1}" = 0 ] && echo "xe_mix: exp: $got fillers, tails and hot landed, no expiring one: ok" || { echo "xe_mix: FAIL exp: landed ${got:-?} fillers, tails and hot, ${ge:-?} expiring (want 0)"; fail=1; }
    [ "${nl:-0}" -ge 1 ] && [ "${nb:-1}" = 0 ] && echo "xe_mix: exp: the hold's waiting count 0 on all $nl stats lines from the last landing on: ok" || { echo "xe_mix: FAIL exp: the hold's waiting count not 0 on ${nb:-?} of ${nl:-?} stats lines from the last landing on (want 0 of at least 1)"; fail=1; }
  fi
done
[ $fail = 0 ] && { echo "xe_mix: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"; }
exit $fail

#!/usr/bin/env bash
# The sustained transaction rate of a devnet: brings up VALS on a localnet
# (scripts/mixnet/up.sh, no followers; fund the load accounts first with
# scripts/mixnet/fund.sh), then for each rate of RATES runs
# scripts/mixnet/load.sh for SECS seconds (ACCOUNTS senders from FIRST,
# into the first tempo validator's RPC; with a tl validator and MP=1 half
# of the senders go only into the tl validators' mempool files, so only
# tl-built blocks carry them) and SETTLE seconds more, and reads the chain
# back. One line per step:
#   ramp rate=<offered> sent=<n> refused=<RPC errors> landed=<tx/s in the
#        blocks built during the load> after=<transactions that landed in
#        the settle> total=<transactions in the step's blocks>
#        blocks=<blocks/s> txs_mean=.. txs_max=.. (transactions per block
#        during the load) gas_p50=.. nullified=<views with no block: view -
#        parentView - 1 over the step's blocks> tl_blocks=<blocks a tl
#        validator built, by proposer key> build_p50=.. build_p99=.. (ms,
#        the tl validators' P lines b= during the load) tl_fail=<P fail
#        lines> refusals=<tempo WARN/ERROR lines about invalid blocks or
#        failed verification during the step>
# landed tracks rate while the devnet keeps up. The devnet is stopped and
# its data removed after (KEEP_NET=1 keeps it).
# usage: scripts/mixnet/ramp.sh <localnet dir> [rates, default "50 100 200 400"] [seconds per step, default 120]
# env: VALS (default "tempo tempo tempo tempo tl tl tl"), ACCOUNTS (default
#      200), FIRST (default 10), MP (default 1), SETTLE (default 20), MIX,
#      MIXNET (default a fresh directory under /tmp), TEMPO_BIN, TL_VAL_BIN
set -u
D=$(cd "$(dirname "$0")" && pwd)
L=${1:?usage: ramp.sh <localnet dir> [rates] [seconds]}; RATES=${2:-50 100 200 400}; SECS=${3:-120}
export MIXNET=${MIXNET:-$(mktemp -d /tmp/ramp.XXXXXX)}
export VALS=${VALS:-tempo tempo tempo tempo tl tl tl} FOLS=${FOLS-}
ACCOUNTS=${ACCOUNTS:-200}; FIRST=${FIRST:-10}; MP=${MP:-1}; SETTLE=${SETTLE:-20}
W=$MIXNET/ramp; mkdir -p "$W"
cleanup() { [ "${KEEP_NET:-0}" = 1 ] || RESET=1 sh "$D/down.sh" > /dev/null 2>&1; }
trap cleanup EXIT
sh "$D/up.sh" "$L" > "$W/up.log" 2>&1 || { echo "ramp: up.sh failed"; cat "$W/up.log"; exit 1; }
RPC=; TLS=; TEMPOS=
for d in "$MIXNET"/run/*; do
  case $(cat "$d/kind") in
  tempo) [ -n "$RPC" ] || RPC=$(cat "$d/rpc"); TEMPOS="$TEMPOS $(cat "$d/log")";;
  tl-validator) TLS="$TLS $(cat "$d/log")";;
  esac
done
[ -n "$RPC" ] || { echo "ramp: VALS needs a tempo validator"; exit 1; }
q() { curl -sf -m 10 -X POST -H 'content-type: application/json' --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":[${2:-}]}" "$RPC" | jq -r '.result // empty' 2> /dev/null; }
fin() { local h; h=$(q eth_getBlockByNumber '"finalized",false' | jq -r '.number // "0x0"' 2> /dev/null); printf '%d' "${h:-0x0}" 2> /dev/null || echo 0; }
# every tl validator proposing (it fetches the chain's history first)
t=0
while :; do
  ok=1; [ "$(fin)" -gt 5 ] || ok=0
  for l in $TLS; do grep -q '^P [0-9]* [0-9]* ' "$l" 2> /dev/null || ok=0; done
  [ $ok = 1 ] && break
  sleep 2; t=$((t + 2)); [ $t -lt 600 ] || { echo "ramp: devnet not up after ${t}s"; exit 1; }
done
sleep 10
HX='function hx(s,  i, v) { s = tolower(s); sub(/^0x/, "", s); v = 0; for (i = 1; i <= length(s); i++) v = v * 16 + index("0123456789abcdef", substr(s, i, 1)) - 1; return v }'
# blocks a..b as "<number> <timestamp ms> <txs> <gas> <view> <parentView> <proposer> <hash>"
blocks() {
  local a=$1 b=$2 s
  : > "$W/blk"
  s=$a
  while [ "$s" -le "$b" ]; do
    awk -v a="$s" -v b="$((s + 99 < b ? s + 99 : b))" 'BEGIN { printf "["; for (i = a; i <= b; i++) printf "%s{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"eth_getBlockByNumber\",\"params\":[\"0x%x\",false]}", (i > a ? "," : ""), i, i; printf "]" }' > "$W/bq.json"
    curl -sf -m 60 -X POST -H 'content-type: application/json' --data @"$W/bq.json" "$RPC" |
      jq -r 'sort_by(.id) | .[] | .result | "\(.number) \(.timestampMillis) \(.transactions | length) \(.gasUsed) \(.consensusContext.view) \(.consensusContext.parentView) \(.consensusContext.proposer) \(.hash)"' >> "$W/blk"
    s=$((s + 100))
  done
  awk "$HX"' { print hx($1), hx($2), $3, hx($4), $5, $6, $7, $8 }' "$W/blk" > "$W/blk.d"
}
pct() { sort -n | awk -v f="$1" '{ v[NR] = $1 } END { if (NR == 0) { print "-"; exit } i = int(NR * f); if (i < NR * f) i++; if (i < 1) i = 1; print v[i] }'; }
echo "ramp: vals=[$VALS] accounts=$ACCOUNTS secs=$SECS rpc=$RPC tl=$(echo $TLS | wc -w) up after ${t}s, finalized $(fin)"
for R in $RATES; do
  h0=$(fin)
  for l in $TEMPOS; do wc -l < "$l"; done > "$W/tlines"
  mpo=; [ "$MP" = 1 ] && [ -n "$TLS" ] && mpo=auto
  LOAD_DIR=$W/load-$R RATE=$R ACCOUNTS=$ACCOUNTS FIRST=$FIRST MEMPOOL_OUT=$mpo bash "$D/load.sh" "$RPC" "$SECS" > "$W/load-$R.log" 2>&1
  # the load's own ticks (load.sh reads every sender's nonces first)
  t0=$(awk '$1 == "load" && $2 ~ /^[0-9]+$/ { print $2 * 1000; exit }' "$W/load-$R.log"); t0=${t0:-0}
  t1=$(awk '$1 == "load" && $2 ~ /^[0-9]+$/ { t = $2 } END { print t * 1000 + 1000 }' "$W/load-$R.log")
  sleep "$SETTLE"
  h1=$(fin)
  blocks $((h0 + 1)) "$h1"
  sent=$(sed -n 's/^load summary: .* sent=\([0-9]*\) .*/\1/p' "$W/load-$R.log"); sent=${sent:-0}
  ref=$(sed -n 's/^load summary: .* rpc_errors=\([0-9]*\) .*/\1/p' "$W/load-$R.log"); ref=${ref:-0}
  # the tl validators' proposer keys: those of the blocks whose digest a tl
  # validator printed in a P line
  for l in $TLS; do awk '$1 == "P" && $3 ~ /^[0-9]+$/ { d = tolower($4); sub(/^0x/, "", d); print "0x" d }' "$l"; done | sort -u > "$W/pd"
  awk 'NR == FNR { p[$1] = 1; next } ($8 in p) { print $7 }' "$W/pd" "$W/blk.d" | sort -u > "$W/tlkeys"
  : > "$W/txs"; : > "$W/gas"
  read -r landed after bps nul tlb tot mean <<EOF
$(awk -v t0="$t0" -v t1="$t1" -v kf="$W/tlkeys" -v tf="$W/txs" -v gf="$W/gas" 'BEGIN { while ((getline k < kf) > 0) tk[k] = 1 }
  { if ($2 >= t0 && $2 <= t1) { n += $3; nb++; print $3 > tf; print $4 > gf } else if ($2 > t1) a += $3
    if ($5 > $6 + 1 && $6 > 0) nul += $5 - $6 - 1
    if ($7 in tk) tl++; all += $3 }
  END { d = (t1 - t0) / 1000; printf "%.1f %d %.2f %d %d %d %.1f\n", n / d, a, nb / d, nul, tl, all, (nb ? n / nb : 0) }' "$W/blk.d")
EOF
  txsmax=$(pct 1 < "$W/txs"); gas50=$(pct 0.5 < "$W/gas")
  for l in $TLS; do awk -v t0="$t0" -v t1="$t1" '$1 == "P" && $3 ~ /^[0-9]+$/ { w = 0; b = ""; for (i = 5; i <= NF; i++) { if ($i ~ /^w=/) w = substr($i, 3); if ($i ~ /^b=/) b = substr($i, 3) } if (w >= t0 && w <= t1 && b != "") print b }' "$l"; done > "$W/b"
  b50=$(pct 0.5 < "$W/b"); b99=$(pct 0.99 < "$W/b")
  tf=0; for l in $TLS; do tf=$((tf + $(awk -v t0="$t0" -v t1="$t1" '$1 == "P" && $3 == "fail" { for (i = 4; i <= NF; i++) if ($i ~ /^w=/ && substr($i, 3) >= t0 && substr($i, 3) <= t1) n++ } END { print n + 0 }' "$l"))); done
  rf=0; i=0
  for l in $TEMPOS; do i=$((i + 1)); s=$(sed -n "${i}p" "$W/tlines")
    rf=$((rf + $(tail -n +"$((s + 1))" "$l" | grep -E 'WARN|ERROR' | grep -ciE 'invalid|refus|reject|verif[a-z]* fail|fail[a-z]* (to )?verif') )); done
  echo "ramp rate=$R sent=$sent refused=$ref landed=$landed after=$after total=$tot blocks=$bps txs_mean=$mean txs_max=$txsmax gas_p50=$gas50 nullified=$nul tl_blocks=$tlb build_p50=$b50 build_p99=$b99 tl_fail=$tf refusals=$rf heights=$((h0 + 1))..$h1"
done

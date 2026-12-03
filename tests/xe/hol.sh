#!/bin/bash
# Head-of-line blocking at xe's intake (src-tl/xe/xe_in.tl, docs/engine/
# xe_intake.md section 9): a lone STATE_FILES=xe validator (TL_XE_SRC=1,
# tests/node/pipe_devnet step 1, nothing fed from the node input) takes hot
# transfers pipelined behind general transactions on the same keep-alive
# connections while it builds big blocks back to back (a flood of hot ones on
# other connections keeps its pool deep; the build deadline VAL_K and
# GAS_LIMIT as tests/xe/big.sh's, so a block holds what the pool has, up to
# PR_MAXTX). A front worker answers a connection's requests in order, so a
# hot request behind a general one waits for the general one's answer, which
# pl_admit gives (today's path); with TL_XE_GADM=1, which the run sets,
# general admission's own process gives it (node/spv.tl spv_gstart) rather
# than the consensus process between the leader's steps.
# tests/xe/hol_send.sh is the hook. Checks:
#  - every transaction admitted and landed, the lone run ok;
#  - the leader built at least MIN_BUSY (2) blocks of more than HOL_BUSY
#    (2,000) transactions while the flood lasted, their median build at
#    least MIN_BUILD (150) ms: the run did block back to back (the
#    precondition: the offered load is calibrated to it, below);
#  - the probe's hot requests sent while the flood lasted were answered in
#    p90 at most half the busy blocks' median build (at most LAT_MAX,
#    300 ms): a general answer, and the hot ones behind it, do not wait for
#    the leader's build (before TL_XE_GADM: p90 about one build);
#  - the probe's answers while the flood lasted at least MIN_RATE (500) a
#    second;
#  - every connection answered to its last request (tests/xe/hol_send.sh
#    names one that stopped: HOL_TMO (60) s without an answer), and no front
#    worker freed a position its staged list still held (the stats line's
#    fwq stale 0).
# usage: bash tests/xe/hol.sh   env: VAL (an xe validator ELF; built when
#        unset), VAL_T (400), VAL_K (3000), GAS_LIMIT (4000000000), MIN_BUSY,
#        MIN_BUILD, MIN_RATE, LAT_MAX (300), HOL_LOAD, HOL_LOADS (below),
#        HOL_* (tests/xe/hol_send.sh's; HOL_NF is level 1's flood),
#        VAL_ENV_X (more validator environment), W (work dir, kept with
#        KEEP=1 or on failure)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_hol.XXXXXX")}
mkdir -p "$W"
VAL_T=${VAL_T:-400}; VAL_K=${VAL_K:-3000}; GAS_LIMIT=${GAS_LIMIT:-4000000000}
MIN_BUSY=${MIN_BUSY:-2}; MIN_BUILD=${MIN_BUILD:-150}; MIN_RATE=${MIN_RATE:-500}; LAT_MAX=${LAT_MAX:-300}
fail=0
if [ -z "${VAL:-}" ]; then
  VAL=$W/val_xe
  STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc "$VAL" > "$VAL.log" 2>&1 || { tail -n 5 "$VAL.log"; echo "xe_hol: FAIL build xe"; exit 1; }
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
# The offered load, calibrated to the precondition. hol_send.sh offers the
# flood at once, so the leader builds full blocks (PR_MAXTX, 32,768) and then
# the remainder; with two busy blocks their median is the remainder's build,
# which fast hardware makes shorter than MIN_BUILD (f4-metal: 116-145 ms at
# 40,000), and the check then says nothing. Level L offers L x HOL_NF
# (40,000) flood transfers, so more of the busy blocks are full ones. Without
# HOL_LOAD the run steps through HOL_LOADS (1 2 3 4) and the first level whose
# run meets the precondition is the check ("calibrated load"); a run that
# fails outright stops the steps and is judged as it is. HOL_LOAD=L runs level
# L alone, so both arms of an A/B run at one load (the level clean main
# calibrates to). The precondition still unmet at the last level is no
# verdict, never a pass: "precondition not reached at max load", exit 2.
NF0=${HOL_NF:-40000}
LOADS=${HOL_LOAD:-${HOL_LOADS:-1 2 3 4}}
LMAX=$(echo "$LOADS" | awk '{ print $NF }')
run_at() { # level: its lone run; its results in nl p50 p90 pa wms bmed nb (nl empty: none)
  L=$1; RW=$W/load$L; mkdir -p "$RW"; RL=$RW/run.log; P=$RW/run/lone
  b=$(freebase)
  env HOL_NF=$((NF0 * L)) VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=600 \
    KEEP=1 W=$RW/run VAL=$VAL VAL_STATE=full STEPS=1 VAL_ENV="TL_XE_SRC=1 TL_XE_GADM=1 ${VAL_ENV_X:-}" PER=1 EXP=0 NOFEED=1 \
    VAL_T=$VAL_T VAL_K=$VAL_K GAS_LIMIT=$GAS_LIMIT LONE_HOOK=tests/xe/hol_send.sh bash tests/node/pipe_devnet/run.sh > "$RL" 2>&1 &
  PD=$!
  wait "$PD" || :
  PD=
  read -r nl p50 p90 pa wms bmed nb < "$P.hol" 2> /dev/null || nl=
}
pre() { [ -n "$nl" ] && [ "$nb" -ge "$MIN_BUSY" ] && [ "$bmed" -ge "$MIN_BUILD" ]; }
for L in $LOADS; do
  run_at "$L"
  pre || ! grep -q '^pipe_devnet: ok' "$RL" || [ -z "$nl" ] || [ "$L" = "$LMAX" ] || {
    echo "xe_hol: load $L (HOL_NF=$((NF0 * L))): $nb busy blocks, their median build $bmed ms, under $MIN_BUSY, $MIN_BUILD ms: next load"; continue; }
  break
done
if [ -n "${HOL_LOAD:-}" ]; then lw="load $L (HOL_LOAD=$HOL_LOAD, HOL_NF=$((NF0 * L)))"
else lw="calibrated load $L (HOL_LOADS $(echo $LOADS | tr ' ' ,), HOL_NF=$((NF0 * L)))"; fi
echo "xe_hol: $lw: busy-block median build ${bmed:-none} ms over ${nb:-0} busy blocks"
grep -a '^hol_send: ' "$RL" | sed "s/^/xe_hol: /" || :
grep -q '^pipe_devnet: ok' "$RL" && echo "xe_hol: lone run (ports $b..$((b + 5))): ok" || { echo "xe_hol: FAIL lone run: $(grep -a '^FAIL' "$RL" | head -3 | tr '\n' ' ')"; fail=1; }
[ ! -s "$P.hookerr" ] || { echo "xe_hol: FAIL hol_send.sh: $(head -n 3 "$P.hookerr" | tr '\n' ' ')"; fail=1; }
nov=0
if [ -z "$nl" ]; then echo "xe_hol: FAIL no results from hol_send.sh"; fail=1
else
  lat=$(( bmed / 2 )); [ "$lat" -le "$LAT_MAX" ] || lat=$LAT_MAX
  rate=$(( pa * 1000 / (wms + 1) ))
  pre && echo "xe_hol: $nb busy blocks, their median build $bmed ms (at least $MIN_BUSY, $MIN_BUILD ms): ok" ||
    { echo "xe_hol: $nb busy blocks, their median build $bmed ms at load $L, the last (want at least $MIN_BUSY, $MIN_BUILD ms: the leader did not build back to back): no verdict"; nov=1; }
  [ "$nl" -gt 0 ] && [ "$p90" -ge 0 ] && [ "$p90" -le "$lat" ] && echo "xe_hol: the probe's $nl hot requests sent during the flood answered in p90 $p90 ms (p50 $p50), at most $lat ms (load $L): ok" ||
    { echo "xe_hol: FAIL the probe's $nl hot requests sent during the flood answered in p90 $p90 ms (p50 $p50), want at most $lat ms (half the busy blocks' median build, $bmed ms, at most $LAT_MAX)"; fail=1; }
  [ "$rate" -ge "$MIN_RATE" ] && echo "xe_hol: the probe's answers during the flood's $wms ms: $pa ($rate/s, at least $MIN_RATE): ok" ||
    { echo "xe_hol: FAIL the probe's answers during the flood's $wms ms: $pa ($rate/s, want at least $MIN_RATE)"; fail=1; }
fi
st=$(cat "$P.out" "$P.err" 2> /dev/null | grep -a 'node: xin in/adm' | tail -n 1 || :)
echo "xe_hol: admission's last stats line: ${st:-none}" | cut -c1-400
# a front worker never frees a position its staged list still holds (src-tl/
# xe/xe_in.tl xin_fw_answers): one that did left the list's head a position
# nobody answers again, and the connection, then the worker, stopped
fs=$(echo "$st" | sed -n 's/.* fwq stale \([0-9][0-9]*\) .*/\1/p')
[ "${fs:-x}" = 0 ] && echo "xe_hol: no front worker freed a position it still listed (fwq stale 0): ok" ||
  { echo "xe_hol: FAIL front workers freed positions they still listed: fwq stale ${fs:-missing}"; fail=1; }
if [ $fail = 0 ] && [ $nov = 0 ]; then echo "xe_hol: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"; exit 0
elif [ $fail = 0 ]; then echo "xe_hol: FAIL precondition not reached at max load"; echo "xe_hol: no verdict (work dir $W)"; exit 2
else echo "xe_hol: FAIL (work dir $W)"; exit 1; fi

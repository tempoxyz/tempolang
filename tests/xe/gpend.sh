#!/bin/bash
# The RPC's reads of pooled general transactions with xe's general
# admission in a process of its own (TL_XE_GADM=1, docs/engine/xe_intake.md
# section 9): that process's RPC pool holds the general transactions the
# RPC admitted, while the consensus process answers eth_getTransactionCount
# at "pending" and eth_getTransactionByHash, which ask it (src-tl/xe/
# xe_gadm_glue.tl spv_gnonce, spv_gtx). A lone STATE_FILES=xe validator
# (TL_XE_SRC=1, tests/node/pipe_devnet step 1, nothing fed from the node
# input), run with TL_XE_GADM=1 and with TL_XE_GADM=0; tests/xe/gpend_send.sh
# is the hook: EIP-1559 nonce chains, 2D-nonce, fee-token and sponsored 0x76
# transactions, and the same kinds one nonce ahead (queued, never
# included), each read right after it was admitted. Checks, in each run:
#  - every transaction admitted;
#  - each chain's sender's pending nonce 1 + GP_NT (3) whatever its latest
#    one, at least one read while its latest was below (before the fix,
#    with TL_XE_GADM=1: the latest one); a queued sender's latest and
#    pending nonce 1;
#  - each transaction by hash: its own hash, its sender as from, at least
#    one read before it was included (before: null), a queued one with no
#    block number, then again 3 blocks later;
#  - with TL_XE_GADM=1 the process ran and answered every question in time
#    (its stats line's gq <answered>/<late>: at least the reads, none late);
#    with TL_XE_GADM=0 it did not run.
# GP_D3=1: the same over disk3 (STATE_FILES=xe XE_COLD=disk3, VAL_STATE=
# xe_d3), where the process reads the state through the store's reserved
# reader slot: TL_XE_GADM=1 with TL_SPLITVAL=1 (the slot) passes every check
# above, and TL_XE_GADM=1 without it says it stays off ("needs
# TL_SPLITVAL=1") and admits in the consensus process, checked as
# TL_XE_GADM=0 (before the fix the process's first state read halted the
# node: "a forked process read the state with no reader slot").
# usage: bash tests/xe/gpend.sh   env: VAL (an xe validator ELF; built when
#        unset), GP_* (tests/xe/gpend_send.sh's), W (work dir, kept with
#        KEEP=1 or on failure)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_gpend.XXXXXX")}
mkdir -p "$W"
NT=${GP_NT:-3}
fail=0
D3=${GP_D3:-0}
VS=full; MODES="1 0"
[ "$D3" = 1 ] && { VS=xe_d3; MODES="1 n"; }
if [ -z "${VAL:-}" ]; then
  VAL=$W/val_xe
  if [ "$D3" = 1 ]; then STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc "$VAL" > "$VAL.log" 2>&1
  else STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc "$VAL" > "$VAL.log" 2>&1; fi || { tail -n 5 "$VAL.log"; echo "xe_gpend: FAIL build xe"; exit 1; }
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
for g in $MODES; do
  t="gadm=$g"; ge="TL_XE_GADM=$g"
  [ "$D3" = 1 ] && [ "$g" = 1 ] && { t="disk3 gadm=1 splitval=1"; ge="TL_XE_GADM=1 TL_SPLITVAL=1"; }
  [ "$g" = n ] && { t="disk3 gadm=1 no slot"; ge="TL_XE_GADM=1"; }
  b=$(freebase)
  env VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=600 \
    KEEP=1 W=$W/run$g VAL=$VAL VAL_STATE=$VS STEPS=1 VAL_ENV="TL_XE_SRC=1 $ge" PER=1 EXP=0 NOFEED=1 \
    LONE_HOOK=tests/xe/gpend_send.sh bash tests/node/pipe_devnet/run.sh > "$W/run$g.log" 2>&1 &
  PD=$!
  wait "$PD" || :
  PD=
  P=$W/run$g/lone
  # over disk3 pipe_devnet also wants xe's kernel to have run a transaction
  # (xe_tx); this hook sends general transactions only, so that one is not
  # a failure here
  lf=$(grep -a '^FAIL' "$W/run$g.log" | grep -v "xe's kernel ran no transaction over disk3" || :)
  { grep -q '^pipe_devnet: ok' "$W/run$g.log" || { [ "$D3" = 1 ] && [ -z "$lf" ]; }; } && echo "xe_gpend: $t: lone run (ports $b..$((b + 5))): ok" || { echo "xe_gpend: FAIL $t: lone run: $(grep -a '^FAIL' "$W/run$g.log" | head -3 | tr '\n' ' ')"; fail=1; }
  [ ! -s "$P.hookerr" ] || { echo "xe_gpend: FAIL $t: gpend_send.sh: $(head -n 3 "$P.hookerr" | tr '\n' ' ')"; fail=1; }
  read -r at h0 h2 < "$P.gp" 2> /dev/null || at=
  if [ -z "$at" ] || [ ! -s "$P.gpr" ]; then echo "xe_gpend: FAIL $t: no results from gpend_send.sh"; fail=1; continue; fi
  ns=$(awk '$2 == "s"' "$P.gpr" | wc -l); na=$(awk '$2 == "s" && $5 ~ /^0x[0-9a-f]+$/ && length($5) == 66' "$P.gpr" | wc -l)
  [ "$ns" -gt 0 ] && [ "$na" = "$ns" ] && echo "xe_gpend: $t: $na of $ns admitted ($at attempts, heads $h0 to $h2): ok" ||
    { echo "xe_gpend: FAIL $t: $na of $ns admitted: $(awk '$2 == "s" && $5 !~ /^0x/' "$P.gpr" | head -n 2 | cut -d' ' -f3- | tr '\n' ' ' | cut -c1-200)"; fail=1; }
  # the nonce reads: "<attempt> n <set> <address> <latest> <pending>"
  nn=$(awk '$2 == "n"' "$P.gpr" | wc -l)
  nb=$(awk -v t="$NT" '$2 == "n" && !(($3 == "a" && $6 == 1 + t) || ($3 == "g" && $5 == 1 && $6 == 1))' "$P.gpr" | wc -l)
  nd=$(awk -v a="$at" -v t="$NT" '$1 == a && $2 == "n" && $3 == "a" && $5 < 1 + t' "$P.gpr" | wc -l)
  [ "$nn" -gt 0 ] && [ "$nb" = 0 ] && [ "$nd" -gt 0 ] && echo "xe_gpend: $t: $nn pending nonce reads right (a chain's 1 + $NT, $nd of them while its latest was below; a queued sender's 1): ok" ||
    { echo "xe_gpend: FAIL $t: $nb of $nn pending nonce reads wrong, $nd while a chain's latest was below (want none wrong, at least one below): $(awk -v t="$NT" '$2 == "n" && !(($3 == "a" && $6 == 1 + t) || ($3 == "g" && $5 == 1 && $6 == 1)) { print $3, $4, "latest", $5, "pending", $6 }' "$P.gpr" | head -n 3 | tr '\n' ' ')"; fail=1; }
  # by hash: "<attempt> t <set> <hash> <address> <answer's hash> <from> <blockNumber>"
  tn=$(awk '$2 == "t"' "$P.gpr" | wc -l)
  tb=$(awk '$2 == "t" && !($6 == $4 && $7 == $5 && ($3 != "g" || $8 == "null"))' "$P.gpr" | wc -l)
  td=$(awk -v a="$at" '$1 == a && $2 == "t" && $3 != "g" && $8 == "null"' "$P.gpr" | wc -l)
  [ "$tn" -gt 0 ] && [ "$tb" = 0 ] && [ "$td" -gt 0 ] && echo "xe_gpend: $t: $tn transactions by hash right (their hash and sender; $td read before inclusion; the queued ones with no block number): ok" ||
    { echo "xe_gpend: FAIL $t: $tb of $tn transactions by hash wrong, $td read before inclusion (want none wrong, at least one before): $(awk '$2 == "t" && !($6 == $4 && $7 == $5 && ($3 != "g" || $8 == "null")) { print $3, $4, "->", $6, $7, $8 }' "$P.gpr" | head -n 2 | tr '\n' ' ' | cut -c1-300)"; fail=1; }
  gn=$(wc -l < "$P.gpg"); gb=$(awk '!($2 == $1 && $3 == "null")' "$P.gpg" | wc -l)
  [ "$gn" -gt 0 ] && [ "$gb" = 0 ] && echo "xe_gpend: $t: $gn queued transactions still pooled by hash at head $h2: ok" ||
    { echo "xe_gpend: FAIL $t: $gb of $gn queued transactions not pooled by hash at head $h2: $(awk '!($2 == $1 && $3 == "null")' "$P.gpg" | head -n 2 | tr '\n' ' ')"; fail=1; }
  gq=$(cat "$P.out" "$P.err" 2> /dev/null | grep -a '^node: mpool busy/rep/ops' | tail -n 1 | sed -n 's/.* gq \([0-9]*\/[0-9]*\).*/\1/p' || :)
  if [ "$g" = 1 ]; then
    ga=${gq%/*}; gl=${gq#*/}
    [ -n "$gq" ] && [ "$ga" -ge $((nn + tn + gn)) ] && [ "$gl" = 0 ] && echo "xe_gpend: $t: general admission's process answered $ga questions, none late: ok" ||
      { echo "xe_gpend: FAIL $t: general admission's process's answers (gq answered/late): ${gq:-none} (want at least $((nn + tn + gn)), none late)"; fail=1; }
  else
    ! grep -aq '^node: mpool busy/rep/ops' "$P.err" "$P.out" 2> /dev/null && echo "xe_gpend: $t: no general admission's process: ok" ||
      { echo "xe_gpend: FAIL $t: general admission's process ran"; fail=1; }
    if [ "$g" = n ]; then
      grep -aq 'TL_XE_GADM=1 over a disk store needs TL_SPLITVAL=1' "$P.err" "$P.out" 2> /dev/null && echo "xe_gpend: $t: it said it stays off: ok" ||
        { echo "xe_gpend: FAIL $t: no 'needs TL_SPLITVAL=1' line"; fail=1; }
    fi
  fi
  ! grep -aq 'no reader slot' "$P.err" "$P.out" 2> /dev/null || { echo "xe_gpend: FAIL $t: a forked process read the state with no reader slot"; fail=1; }
done
if [ $fail = 0 ]; then echo "xe_gpend: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"
else echo "xe_gpend: FAIL (work dir $W)"; fi
exit $fail

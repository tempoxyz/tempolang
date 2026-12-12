#!/bin/bash
# JSON-RPC batches at xe's intake (src-tl/xe/xe_in.tl xin_fw_tryb): a lone
# STATE_FILES=xe validator (TL_XE_SRC=1, tests/node/pipe_devnet step 1,
# nothing fed from the node input) takes eth_sendRawTransaction calls in
# batches (tests/xe/batch_send.sh, the hook): a front worker stages every
# call of an all-hot batch through xe_fe and answers the batch from their
# verdicts, sends a batch with a call of another shape on today's path, and
# one with a call admission refuses to today's path with its other calls'
# verdicts kept. The same calls to the STATE_FILES=full validator (today's
# path) give the reference. Checks:
#  - both runs' answers are the same bytes, each transaction hash and time
#    in place of the other run's (the transactions are signed at each run's
#    time);
#  - every admitted transaction landed in both runs;
#  - the xe run staged the batches' hot calls through xe (admission's stats
#    line: at least BATCH_MINADM (80) admitted).
# usage: bash tests/xe/batch.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), XE_ENV (more of the
#        xe validator's environment), W (work dir, kept with KEEP=1 or on
#        failure)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_batch.XXXXXX")}
mkdir -p "$W"
MINADM=${BATCH_MINADM:-80}
fail=0
build() { # build <state> <out>
  STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_batch: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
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
run() { # run <tag> <validator> [env]
  local b; b=$(freebase)
  VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=600 \
  N=1 KEEP=1 W=$W/$1 VAL=$2 REF=$REF VAL_STATE=full STEPS=1 VAL_ENV="${3:-}" ACCOUNTS=20 PER=1 EXP=0 NOFEED=1 \
    LONE_HOOK=tests/xe/batch_send.sh bash tests/node/pipe_devnet/run.sh > "$W/$1.log" 2>&1 &
  PD=$!
  wait "$PD" || :
  PD=
  if grep -q '^pipe_devnet: ok' "$W/$1.log"; then echo "xe_batch: $1 lone run (ports $b..$((b + 5))): ok"
  else echo "xe_batch: FAIL $1 lone run: $(grep '^FAIL' "$W/$1.log" | head -3 | tr '\n' ' ')"; fail=1; fi
  [ ! -s "$W/$1/lone.hookerr" ] || { echo "xe_batch: FAIL $1: batch_send.sh: $(head -n 3 "$W/$1/lone.hookerr" | tr '\n' ' ')"; fail=1; }
}
run xe "$VAL" "TL_XE_SRC=1${XE_ENV:+ $XE_ENV}"
run full "$REF"
norm() { sed -E 's/"0x[0-9a-f]{64}"/"H"/g; s/[0-9]{9,}/T/g' "$1"; }
a1=$W/xe/lone.ans; a0=$W/full/lone.ans
n1=$(wc -l < "$a1" 2> /dev/null || echo 0)
if [ "$n1" = 11 ] && [ -s "$a0" ] && cmp -s <(norm "$a1") <(norm "$a0"); then echo "xe_batch: answers: ok ($n1 requests, byte for byte but the hashes and times)"
else echo "xe_batch: FAIL answers differ ($n1 of 11): $(diff <(norm "$a1") <(norm "$a0") | head -4 | cut -c1-300 | tr '\n' ' ')"; fail=1; fi
for t in xe full; do
  na=$(cat "$W/$t/lone.nadm" 2> /dev/null || echo 0); nl=$(cat "$W/$t/lone.landed" 2> /dev/null || echo -1)
  [ "$na" -gt 0 ] && [ "$na" = "$nl" ] && echo "xe_batch: $t: all $na admitted landed: ok" || { echo "xe_batch: FAIL $t: $nl of $na admitted landed"; fail=1; }
done
xst=$(cat "$W/xe/lone.out" "$W/xe/lone.err" 2> /dev/null | grep -a 'node: xin in/adm' | tail -n 1 || :)
adm=$(echo "$xst" | sed -n 's|.*node: xin in/adm/rdy/fin/pool [0-9]*/\([0-9]*\)/.*|\1|p')
[ "${adm:-0}" -ge "$MINADM" ] && echo "xe_batch: xe admitted $adm through admission (at least $MINADM): ok" || { echo "xe_batch: FAIL xe admitted ${adm:-none} through admission, want at least $MINADM: ${xst:-no stats line}" | cut -c1-400; fail=1; }
if [ $fail = 0 ]; then echo "xe_batch: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"
else echo "xe_batch: FAIL (work dir $W)"; fi
exit $fail

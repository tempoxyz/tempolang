#!/bin/bash
# The RPC hold under xe's intake (src-tl/xe/xe_in.tl, docs/engine/
# xe_intake.md section 7): a lone STATE_FILES=xe validator with
# TL_XE_SRC=1, TL_RPC_HOLD=1 and a long cadence (VAL_T) on
# tests/node/pipe_devnet's one-validator genesis, nothing fed from the node
# input (NOFEED=1); tests/xe/hold_send.sh (LONE_HOOK) checks that a general
# send while the hold is on is refused "txpool is full" at once (never held
# for TL_RPC_HOLD_MS, HOLD_MS here), that a hot one is admitted meanwhile,
# and that the hold releases once the waiting transaction's block landed.
# usage: bash tests/xe/hold.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), VAL_T (20000 ms),
#        HOLD_MS (15000), W (work dir)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_hold.XXXXXX")}
mkdir -p "$W"
VAL_T=${VAL_T:-20000}; HOLD_MS=${HOLD_MS:-15000}; export VAL_T HOLD_MS
build() { # build <state> <out>
  STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_hold: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
# six consecutive free ports below the ephemeral range (as tests/xe/in.sh's freebase)
lim=$(cut -f1 /proc/sys/net/ipv4/ip_local_port_range 2> /dev/null || :); lim=$(( ${lim:-32768} - 10 )); [ "$lim" -ge 20100 ] || lim=50000
b=$(( 20000 + (($$ * 7919 + 10#$(date +%s%N | cut -c10-15)) % ((lim - 20000) / 10)) * 10 ))
taken() { awk 'NR > 1 && $2 ~ /:/ { split($2, a, ":"); v = 0; for (i = 1; i <= 4; i++) v = v * 16 + index("0123456789ABCDEF", substr(a[2], i, 1)) - 1; print v }' /proc/net/tcp /proc/net/tcp6 2> /dev/null | grep -qx "$1\|$(($1 + 1))\|$(($1 + 2))\|$(($1 + 3))\|$(($1 + 4))\|$(($1 + 5))"; }
n=0; while taken "$b" && [ $n -lt 300 ]; do b=$((b + 10)); [ $b -lt "$lim" ] || b=20000; n=$((n + 1)); done
VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=600 \
KEEP=1 W=$W/run VAL=$VAL REF=$REF VAL_STATE=full STEPS=1 NOFEED=1 ACCOUNTS=20 PER=1 EXP=0 VAL_T=$VAL_T \
VAL_ENV="TL_XE_SRC=1 TL_RPC_HOLD=1 TL_RPC_HOLD_MS=$HOLD_MS TL_HOLD_LOG=1" LONE_HOOK=tests/xe/hold_send.sh \
  bash tests/node/pipe_devnet/run.sh > "$W/run.log" 2>&1 || :
grep -a '^hold_send: ' "$W/run.log" | sed 's/^/xe_hold: /' || :
fail=0
grep -q '^pipe_devnet: ok' "$W/run.log" || { echo "xe_hold: FAIL the lone run: $(grep -a '^FAIL' "$W/run.log" | head -n 3 | tr '\n' ' ')"; fail=1; }
[ ! -s "$W/run/lone.hookerr" ] || { echo "xe_hold: FAIL hold_send.sh: $(head -n 3 "$W/run/lone.hookerr" | tr '\n' ' ')"; fail=1; }
[ "$(grep -ac '^hold_send: ok' "$W/run.log" || :)" = 6 ] || { echo "xe_hold: FAIL hold_send.sh did not pass every check"; fail=1; }
if [ $fail = 0 ]; then echo "xe_hold: ok (general refused at once while held, hot admitted, released after the block)"; else echo "xe_hold: FAIL (W=$W)"; exit 1; fi

#!/bin/bash
# Expired transactions under xe's intake (src-tl/xe/xe_pipe.tl xpp_expired):
# a lone STATE_FILES=xe validator with TL_XE_SRC=1 and a long cadence
# (VAL_T) on tests/node/pipe_devnet's one-validator genesis, nothing fed
# from the node input (NOFEED=1); tests/xe/exp_send.sh (LONE_HOOK) sends,
# right after a block, one hot transaction whose valid_before passes before
# the next block (txgen's tip20 shape, valid for EXP_S seconds) and one that
# stays valid, and checks that the next block holds the valid one, that the
# expired one was dropped (the XP line's expd=, struck= 0: never executed,
# never retried) and is in no block.
# usage: bash tests/xe/exp.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), VAL_T (15000 ms),
#        EXP_S (6: the RPC admits valid_before past the head's time + 3), W (work dir)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_exp.XXXXXX")}
mkdir -p "$W"
VAL_T=${VAL_T:-15000}; EXP_S=${EXP_S:-6}; export VAL_T EXP_S
build() { # build <state> <out>
  STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_exp: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
# six consecutive free ports below the ephemeral range (as tests/xe/hold.sh's)
lim=$(cut -f1 /proc/sys/net/ipv4/ip_local_port_range 2> /dev/null || :); lim=$(( ${lim:-32768} - 10 )); [ "$lim" -ge 20100 ] || lim=50000
b=$(( 20000 + (($$ * 7919 + 10#$(date +%s%N | cut -c10-15)) % ((lim - 20000) / 10)) * 10 ))
taken() { awk 'NR > 1 && $2 ~ /:/ { split($2, a, ":"); v = 0; for (i = 1; i <= 4; i++) v = v * 16 + index("0123456789ABCDEF", substr(a[2], i, 1)) - 1; print v }' /proc/net/tcp /proc/net/tcp6 2> /dev/null | grep -qx "$1\|$(($1 + 1))\|$(($1 + 2))\|$(($1 + 3))\|$(($1 + 4))\|$(($1 + 5))"; }
n=0; while taken "$b" && [ $n -lt 300 ]; do b=$((b + 10)); [ $b -lt "$lim" ] || b=20000; n=$((n + 1)); done
VPORT=$b VRPC=$((b + 1)) XPORT=$((b + 2)) XRPC=$((b + 3)) FPORT=$((b + 4)) FRPC=$((b + 5)) TIMEOUT=600 \
KEEP=1 W=$W/run VAL=$VAL REF=$REF VAL_STATE=full STEPS=1 NOFEED=1 ACCOUNTS=20 PER=1 EXP=0 VAL_T=$VAL_T \
VAL_ENV="TL_XE_SRC=1" LONE_HOOK=tests/xe/exp_send.sh \
  bash tests/node/pipe_devnet/run.sh > "$W/run.log" 2>&1 || :
grep -a '^exp_send: ' "$W/run.log" | sed 's/^/xe_exp: /' || :
fail=0
grep -q '^pipe_devnet: ok' "$W/run.log" || { echo "xe_exp: FAIL the lone run: $(grep -a '^FAIL' "$W/run.log" | head -n 3 | tr '\n' ' ')"; fail=1; }
[ ! -s "$W/run/lone.hookerr" ] || { echo "xe_exp: FAIL exp_send.sh: $(head -n 3 "$W/run/lone.hookerr" | tr '\n' ' ')"; fail=1; }
[ "$(grep -ac '^exp_send: ok' "$W/run.log" || :)" = 4 ] || { echo "xe_exp: FAIL exp_send.sh did not pass every check"; fail=1; }
if [ $fail = 0 ]; then echo "xe_exp: ok (an admitted transaction past its valid_before dropped at the selection, never struck or retried; the valid one included)"; else echo "xe_exp: FAIL (W=$W)"; exit 1; fi

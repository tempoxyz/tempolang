#!/bin/bash
# Early refusal under a full pool (node/rpc_fw.tl fw_xearly, TL_FW_EARLY=1,
# with TL_FW_RFULL=1's full-ring bound; both off by default): a lone
# STATE_FILES=xe validator (TL_XE_SRC=1) on tests/node/pipe_devnet's
# one-validator genesis, nothing fed from the node input, its front workers
# counting the pool full from TL_FW_XHI (EARLY_XHI, 64) pooled records on,
# and tests/xe/early_send.sh sending EARLY_N (2000) hot transactions at once
# over 16 pipelined connections. Every answer must be a hash or "txpool is
# full", every "txpool is full" byte for byte xe_in.tl's late refusal; some
# must be refused before any decode (the workers' early counts), and those
# never reach a sender recovery: the workers' recoveries stay at most the
# requests not refused early.
# usage: bash tests/xe/early.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), EARLY_ENV (more
#        validator environment, e.g. TL_XE_ADM_PROC=1 or TL_FW_ZC=1), W
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_early.XXXXXX")}
mkdir -p "$W"
export EARLY_N=${EARLY_N:-2000}
build() { # build <state> <out>
  STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_early: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
KEEP=1 W=$W/run VAL=$VAL REF=$REF VAL_STATE=full VAL_ENV="TL_XE_SRC=1 TL_FW_EARLY=1 TL_FW_RFULL=1 TL_FW_STATS=1 TL_FW_XHI=${EARLY_XHI:-64} ${EARLY_ENV:-}" STEPS=1 NOFEED=1 \
  LONE_HOOK=tests/xe/early_send.sh bash tests/node/pipe_devnet/run.sh > "$W/run.log" 2>&1 || :
grep -E '^early_(send|post): ' "$W/run.log" | sed 's/^/xe_early: /' || :
p=$(ls "$W"/run/*.epost 2> /dev/null | head -1)
f1=${p%.epost}.fw1
fail=0
grep -q '^early_send: ok' "$W/run.log" || fail=1
if [ $fail = 0 ]; then
  # the last stats line of each worker
  read -r early rec < <(awk '{ for (i = 2; i <= NF; i++) { split($i, a, "="); v[a[1]] = a[2] } s = v["s"]; e[s] = v["early"]; r[s] = v["rec"] } END { for (s in e) { te += e[s]; tr += r[s] } print te + 0, tr + 0 }' "$f1")
  read -r ok full other bad < <(python3 -I -c 'import json, sys; r = json.load(open(sys.argv[1])); print(r["ok"], r["full"], r["other"], len(r["bad_full"]))' "$p")
  echo "xe_early: $ok admitted, $full txpool is full ($early before any decode), $other other; recoveries $rec"
  [ "$other" = 0 ] || { echo "xe_early: FAIL answers other than a hash or txpool is full"; fail=1; }
  [ "$bad" = 0 ] || { echo "xe_early: FAIL a txpool is full answer differs from the late refusal's bytes"; fail=1; }
  [ "$early" -gt 0 ] || { echo "xe_early: FAIL no request was refused early"; fail=1; }
  [ "$full" -ge "$early" ] || { echo "xe_early: FAIL fewer refusals answered than counted"; fail=1; }
  [ "$rec" -le $((EARLY_N - early)) ] || { echo "xe_early: FAIL $rec recoveries for $((EARLY_N - early)) requests not refused early"; fail=1; }
fi
if [ $fail = 0 ]; then echo "xe_early: ok"; [ -n "${KEEP:-}" ] || rm -rf "$W"
else echo "xe_early: FAIL (work dir $W)"; fi
exit $fail

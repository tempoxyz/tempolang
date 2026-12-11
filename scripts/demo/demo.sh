#!/usr/bin/env bash
# demo.sh: one-command live demo of tempolang's in-memory xe validator at
# 300k tx/s offered (docs/REAL_STATE.md, the 246k tx/s row). Runs on a demo
# box prepared once (scripts/demo/README.md, Box setup); reuses
# scripts/engine/xe_box.sh for everything (gate, run, verify, show).
#
#   scripts/demo/demo.sh            clock gate, then a lone validator under
#                                   the tip20 load for 45 s with a live
#                                   readout, then a summary line
#   VERIFY=1 scripts/demo/demo.sh   the same, then Rust tempo replays every
#                                   block the run finalized (about an hour)
#
# env: BUNDLE (the xe bundle; default the newest $SD/bundle/xe-*), TAG
# (demo-<time>), TPS (300000), DURATION (45), GATE_MIN (3700), SD
# (/data/storage), DEMO_ARGS (more xe_box.sh run VAR=value words, appended).
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd); cd "$root"
SD=${SD:-/data/storage}; export SD
TPS=${TPS:-300000}; DURATION=${DURATION:-45}; GATE_MIN=${GATE_MIN:-3700}; VERIFY=${VERIFY:-0}
TAG=${TAG:-demo-$(date -u +%Y%m%d-%H%M%S)}
BUNDLE=${BUNDLE:-$(ls -t "$SD"/bundle/xe-* 2> /dev/null | grep -v '\.syms$' | head -n 1)}
xb=scripts/engine/xe_box.sh
if [ -t 1 ]; then B=$'\033[1m'; D=$'\033[2m'; G=$'\033[32m'; Rd=$'\033[31m'; R=$'\033[0m'; else B= D= G= Rd= R=; fi
say() { printf '%s\n' "$*"; }
die() { say "${Rd}${B}demo: $*${R}" >&2; exit 1; }
num() { printf '%s' "${1%.*}" | sed ':a; s/\B[0-9]\{3\}\>/,&/; ta'; }
[ -n "$BUNDLE" ] && [ -e "$BUNDLE" ] || die "no xe bundle (BUNDLE, or $SD/bundle/xe-*): see scripts/demo/README.md, Box setup"
[ "$VERIFY" = 0 ] || [ -x "$SD/bin/tempo-reth" ] || die "VERIFY=1 needs Rust tempo at $SD/bin/tempo-reth (xe_box.sh setup)"
sudo -n true 2> /dev/null || die "needs passwordless sudo (xe_box.sh run is root's)"

commit=$(git rev-parse --short=9 HEAD)
say ""
say "${B}tempolang xe: one validator, tip20 transfers at $(num "$TPS") tx/s offered for ${DURATION} s${R}"
say "${D}tree $commit  bundle $(basename "$BUNDLE")  tag $TAG  verify=$VERIFY${R}"
say ""

# 1. the clock gate: the lowest all-core Bzy_MHz on CPUs 0-7 under a spin load
say "${B}[1/3] clock gate${R} ${D}(lowest all-core MHz on CPUs 0-7, at least $GATE_MIN)${R}"
sudo -E env GATE_MIN="$GATE_MIN" SD="$SD" bash "$xb" gate || die "clock gate failed: the box is throttled or turbostat cannot read it"
say ""

# 2. the run: xe_box.sh run with the documented 300k arguments, in the background
args=(DS=bloat1gf TPS="$TPS" DURATION="$DURATION" CPUS=0-23 MEM_CAP=64G COLD=1 GATE_MIN="$GATE_MIN"
  TXGEN_PIPES=8 LOAD_ACCOUNTS=600 TXGEN_CPUS=24-95,120-191 VERIFY="$VERIFY"
  TL_XE=4 TL_XE_SRC=1 TL_FULL_R3=1 TL_PAR=0 TL_WARM_BUILD=0 TL_XE_ACCTS=262144 TL_RPCW=8
  TL_RPC_HOLD=220000 TL_POOL_PENDING=240000 TL_XE_FIN_W=1 ${DEMO_ARGS:-})
tmp=/tmp/$TAG; stopf=$tmp.stop
say "${B}[2/3] the validator and the load${R} ${D}(starting the node takes a minute; xe_box.sh's log: $tmp.log)${R}"
sudo -E env SD="$SD" GATE_MIN="$GATE_MIN" bash -c 'ulimit -n 1048576; exec bash "$0" run "$@"' "$xb" "$TAG" "$BUNDLE" "${args[@]}" > "$tmp.log" 2>&1 &
run=$!
trap 'touch "$stopf"; sudo pkill -f "xe_box.sh run $TAG" 2> /dev/null || :' INT TERM
# the readout ends when the load goes quiet, or when the run ends first
LIVE_TARGET=$TPS LIVE_CSV=$tmp.blocks.csv LIVE_SUM=$tmp.live \
  python3 scripts/demo/live.py "http://127.0.0.1:${PORT:-18545}" "$stopf" &
lp=$!
while kill -0 "$run" 2> /dev/null && kill -0 "$lp" 2> /dev/null; do sleep 1; done
if kill -0 "$lp" 2> /dev/null; then touch "$stopf"; wait "$lp" 2> /dev/null || :; fi
say ""
mv_() { grep -ho "\"metric\":\"$1\",\"value\":[0-9.]*" "$SD/results/$TAG.jsonl" 2> /dev/null | tail -n 1 | sed 's/.*://'; }
# load_sum.py's row lands once the load phase ends (before verify starts)
for _ in $(seq 1 180); do { [ -n "$(mv_ tps)" ] || ! kill -0 "$run" 2> /dev/null; } && break; sleep 1; done
tps=$(mv_ tps); p50=$(mv_ block_p50_ms); p99=$(mv_ block_p99_ms); nb=$(mv_ blocks)
tot=$(sed -n 's/.*total_txs=\([0-9]*\).*/\1/p' "$tmp.live" 2> /dev/null)
[ -n "$tps" ] || { tail -n 20 "$tmp.log" >&2; die "the run gave no tx/s (xe_box.sh's log: $tmp.log)"; }
say "${B}${G}RESULT  $(num "$tps") tx/s mean   block p50 ${p50} ms / p99 ${p99} ms   ${nb} blocks   $(num "${tot:-0}") txs${R}"
say "${D}        tree $commit; the full row: GATE_MIN=$GATE_MIN bash $xb show $TAG${R}"
[ "$VERIFY" = 1 ] && { say ""; say "${B}[3/3] Rust tempo 1.19.0 replays every block${R} ${D}(about an hour; progress: tail -f $tmp.log)${R}"; }
rc=0; wait "$run" || rc=$?
sudo cp "$tmp.log" "$SD/results/$TAG.demo.log" 2> /dev/null || :
sudo cp "$tmp.blocks.csv" "$SD/results/$TAG.blocks.csv" 2> /dev/null || :
if [ "$VERIFY" = 1 ]; then
  rok=$(mv_ rust_import_ok); rb=$(mv_ rust_blocks); vn=$(mv_ verify_n)
  if [ "$rok" = 1 ] && [ -n "$vn" ] && [ "$rb" = "$vn" ]; then
    say "${B}${G}VERIFIED  Rust tempo replayed $rb of $vn blocks; every state root matched${R}"
  else
    say "${B}${Rd}NOT VERIFIED  rust_import_ok=${rok:-?} rust_blocks=${rb:-?} of ${vn:-?} (first bad: $(mv_ rust_first_bad))${R}"; rc=1
  fi
  GATE_MIN="$GATE_MIN" bash "$xb" show "$TAG" | tr ' ' '\n' | grep -E '^(tps|blocks|verify_n|rust_import_ok|rust_blocks|import_ok|gate_mhz)=' | paste -sd' ' || :
else
  say "${D}        not verified (VERIFY=1 adds Rust tempo's replay of every block)${R}"
fi
exit $rc

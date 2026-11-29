#!/bin/sh
# xe's node-level differential check (scripts/test.sh GROUP=xe, "xe_node"):
# the same signed blocks built by the offline builder (scripts/node-build/
# bench.sh) in each mode of XE_MODES and imported, every block executed and
# its state root and receipts checked, by the full-state validator running
# the current node's exec (bench.sh CHECK=1: "RESULT check all_ok=1"). A
# block whose state root, receipts root or any written slot differs from the
# reference's fails the import, so all_ok=1 means identical roots for every
# block.
# With xe's builder path (src-tl/xe/xe_nb.tl: the kernel runs the admitted
# transactions inside the build, TL_XE; bench.sh XE=n), the xe mode runs
# twice: TL_XE=1
# (the kernel's results used; the builder's RESULT line must show xe_tx > 0,
# transactions the kernel ran) and TL_XE=2 (shadow: every admitted
# transaction run by the kernel and by exec and compared, xe_sh_ok > 0; the
# builder exits 70 on the first difference).
#   XE_MODES   builder STATE_FILES modes (default: xe when sources.sh
#              builds it, else nothing: the check skips)
#   XE_NODE_SELF=1  also the harness's self-test, builder full (~9 min on a
#              Hand, mostly the two builds)
#   ACCOUNTS, PER, FEED, VALID, TXG, BLOCKS: bench.sh's (defaults 2000, 4,
#              1500, 25 (an expiring nonce is valid at most 300 s ahead), 1
#              (txgen's tip20 shape), 3); every mode must include transactions
set -u
cd "$(dirname "$0")/../.."
modes=${XE_MODES:-}
if [ -z "$modes" ] && grep -q 'STATE_FILES:-}" = xe' src-tl/node/sources.sh; then modes=xe; fi
[ "${XE_NODE_SELF:-0}" = 1 ] && modes="full $modes"
if [ -z "$modes" ]; then echo "xe_node: skip (no STATE_FILES=xe build yet; XE_NODE_SELF=1 runs the self-test)"; exit 0; fi
T=${TMPDIR:-/tmp}/xe_node.$$
mkdir -p "$T"; [ -n "${XE_NODE_KEEP:-}" ] || trap 'rm -rf "$T"' EXIT INT TERM
fail=0; out=
# one run: builder STATE_FILES=$1 with TL_XE=$2 (empty: unset), label $3
run() {
  # XE=n: bench.sh's own xe builder (nb-xe, built with STATE_FILES=xe, run
  # with TL_XE=n; the checking validator never sees TL_XE). STATE_FILES alone
  # would share the full builder's cached binary name.
  if env STATE_FILES=$1 ${2:+XE=$2} ACCOUNTS=${ACCOUNTS:-2000} PER=${PER:-4} FEED=${FEED:-1500} VALID=${VALID:-25} TXG=${TXG:-1} BLOCKS=${BLOCKS:-3} CHECK=1 \
      W=${W:-$HOME/.cache/tl-build-bench} sh scripts/node-build/bench.sh > "$T/$3.log" 2>&1 &&
     grep -q '^RESULT check all_ok=1' "$T/$3.log"; then
    nt=$(sed -n 's/^RESULT blocks=[0-9]* txs=\([0-9]*\).*/\1/p' "$T/$3.log" | head -n 1)
    if [ "${nt:-0}" = 0 ]; then
      echo "xe_node FAIL $3: the builder included no transaction (txs=${nt:-missing})"; fail=1; return
    fi
    xt=$(sed -n 's/^RESULT blocks=.* xe_tx=\([0-9]*\).*/\1/p' "$T/$3.log" | head -n 1)
    if [ -n "$2" ] && [ "${xt:-0}" = 0 ]; then
      echo "xe_node FAIL $3: the kernel ran no transaction (xe_tx=${xt:-missing})"; fail=1; return
    fi
    if [ "$2" = 2 ] && ! grep -q '^RESULT blocks=.* xe_sh_ok=[1-9]' "$T/$3.log"; then
      echo "xe_node FAIL $3: no shadowed transaction (xe_sh_ok)"; fail=1; return
    fi
    out="$out $3:$(sed -n 's/^RESULT check all_ok=1 blocks=\([0-9]*\).*/all_ok=1,blocks=\1/p' "$T/$3.log"),txs=$nt${xt:+,xe_tx=$xt}"
  else
    echo "xe_node FAIL $3 (builder STATE_FILES=$1${2:+ TL_XE=$2}):"; tail -n 8 "$T/$3.log"; fail=1
  fi
}
for m in $modes; do
  if [ "$m" = xe ] && [ -f src-tl/xe/xe_nb.tl ]; then
    run xe 1 xe
    run xe 2 xe_shadow
  else
    run "$m" "" "$m"
  fi
done
echo "xe_node:$out"
exit $fail

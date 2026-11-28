#!/bin/sh
# xe's node-level differential check (scripts/test.sh GROUP=xe, "xe_node"):
# the same signed blocks built by the offline builder (scripts/node-build/
# bench.sh) in each mode of XE_MODES and imported, every block executed and
# its state root and receipts checked, by the full-state validator running
# the current node's exec (bench.sh CHECK=1: "RESULT check all_ok=1"). A
# block whose state root, receipts root or any written slot differs from the
# reference's fails the import, so all_ok=1 means identical roots for every
# block.
#   XE_MODES   builder STATE_FILES modes (default: xe when sources.sh
#              builds it, else nothing: the check skips)
#   XE_NODE_SELF=1  also the harness's self-test, builder full (~9 min on a
#              Hand, mostly the two builds)
#   ACCOUNTS, PER, TXG, BLOCKS: bench.sh's (defaults 2000, 2, 1 (txgen's
#              tip20 shape), 3)
set -u
cd "$(dirname "$0")/../.."
modes=${XE_MODES:-}
if [ -z "$modes" ] && grep -q 'STATE_FILES:-}" = xe' src-tl/node/sources.sh; then modes=xe; fi
[ "${XE_NODE_SELF:-0}" = 1 ] && modes="full $modes"
if [ -z "$modes" ]; then echo "xe_node: skip (no STATE_FILES=xe build yet; XE_NODE_SELF=1 runs the self-test)"; exit 0; fi
T=${TMPDIR:-/tmp}/xe_node.$$
mkdir -p "$T"; trap 'rm -rf "$T"' EXIT INT TERM
fail=0; out=
for m in $modes; do
  if STATE_FILES=$m ACCOUNTS=${ACCOUNTS:-2000} PER=${PER:-2} TXG=${TXG:-1} BLOCKS=${BLOCKS:-3} CHECK=1 \
      W=${W:-$HOME/.cache/tl-build-bench} sh scripts/node-build/bench.sh > "$T/$m.log" 2>&1 &&
     grep -q '^RESULT check all_ok=1' "$T/$m.log"; then
    out="$out $m:$(sed -n 's/^RESULT check all_ok=1 blocks=\([0-9]*\).*/all_ok=1 blocks=\1/p' "$T/$m.log" | tr ' ' ',')"
  else
    echo "xe_node FAIL builder STATE_FILES=$m:"; tail -n 8 "$T/$m.log"; fail=1
  fi
done
echo "xe_node:$out"
exit $fail

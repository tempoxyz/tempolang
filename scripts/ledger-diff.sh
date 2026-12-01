#!/bin/sh
# The Lean semantics of tl-ledger (lean/Ledger/) against tlc run (interp.tl):
# for each spec, (1) tlc run's own generator (g SEED N, then d) replayed by
# ledgerlean, op by op, and (2) ledgerlean's generator (environment writes
# to every state, arrays, edge amounts) run by tlc run and compared the same
# way. Each op's outcome (ok, revert NAME, fault KIND), nonzero cell count,
# state hash and first failing invariant must agree, and the final dumps.
# A spec in the Rust-style sugar is read through tlc desugar first.
#
#   scripts/ledger-diff.sh [N] [SEED] [SPEC.tl ...]   (defaults 300, 1, every spec)
#
# Needs elan (lean/lean-toolchain pins it). Exit 0 when every op agreed.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
n=${1:-300}
seed=${2:-1}
[ $# -ge 2 ] && shift 2 || shift $#
tlc=${TLC:-$root/seed/tlc}
PATH=$PATH:$HOME/.elan/bin
command -v lake > /dev/null || { echo "ledger-diff: no lake (install elan)" >&2; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/ledgerdiff.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
(cd "$root/lean" && lake build ledgerlean > "$T/build.log" 2>&1) || { tail -n 20 "$T/build.log" >&2; exit 1; }
B=$root/lean/.lake/build/bin/ledgerlean
[ $# -gt 0 ] || set -- "$root"/examples/*.tl "$root"/examples/precompiles/*.tl
bad=0
for f in "$@"; do
  b=$(basename "$f" .tl)
  src=$f
  if grep -q 'require!\|^ *fn \|Map<\|#\[' "$f"; then
    "$tlc" desugar "$f" > "$T/$b.plain.tl"
    src=$T/$b.plain.tl
  fi
  printf 'g %s %s\nd\n' "$seed" "$n" | "$tlc" run "$src" > "$T/$b.tr"
  r1=$("$B" replay "$src" < "$T/$b.tr") || { bad=$((bad + 1)); echo "$r1" | grep DIVERGE | head -n 5; }
  "$B" gen "$src" "$seed" "$n" > "$T/$b.cmd"
  "$tlc" run "$src" < "$T/$b.cmd" > "$T/$b.out"
  r2=$("$B" check "$src" "$T/$b.cmd" "$T/$b.out") || { bad=$((bad + 1)); echo "$r2" | grep DIVERGE | head -n 5; }
  echo "$b: tlc-gen $(echo "$r1" | tail -n 1 | sed 's/^[^:]*: //')"
  echo "$b: lean-gen $(echo "$r2" | tail -n 1 | sed 's/^[^:]*: //')"
done
[ "$bad" -eq 0 ] && echo "ledger-diff: every op agreed" || { echo "ledger-diff: $bad run(s) diverged" >&2; exit 1; }

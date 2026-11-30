#!/bin/sh
# Builds cons_fuzz and node_mc (src-tl/tests/*.files) with the given tl0c and
# runs node_mc's check (src-tl/drivers/node_mc.tl: P1 certify, P2 catch-up
# through cons_fuzz's part D, P3 proposals durable at every crash point);
# its output, its exit status. Used by tests/bugrev/mc_*.rev.
# usage: sh tests/node_mc/run.sh <tl0c> [parts: 1 P1, 2 P3, 3 both; P2 always] [depth]
set -u
T=${1:-seed/tlc}; P=${2:-3}; D=${3:-5}
case $T in /*) ;; *) T=$PWD/$T ;; esac
W=$(mktemp -d "${TMPDIR:-/tmp}/nodemc.XXXXXX")
for nm in cons_fuzz node_mc; do
  { for f in $(bash scripts/list.sh src-tl/tests/$nm.files); do cat src-tl/$f; printf '\n\034'; done; } | "$T" build0 > "$W/$nm" 2> "$W/$nm.err" || { echo "nodemc: build of $nm failed: $(head -c 200 "$W/$nm.err")"; rm -rf "$W"; exit 1; }
  chmod +x "$W/$nm"
done
"$W/node_mc" "$D" 0 "$P" "$W/cons_fuzz" "$W" < tests/node_mc/chain3.txt
rc=$?
rm -rf "$W"
exit $rc

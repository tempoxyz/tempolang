#!/bin/sh
# scripts/meter.d/input_growth.sh's verdict on one node build for
# tests/bugrev (test=): runs the meter over that build alone, prints its
# lines, and exits 1 when one names FN: a function an @input entry reaches
# that allocates a size with no constant bound or regrows under @mem_grow.
# usage: sh tests/bugrev/input_growth.sh follow|follow_full|full|xe|disk3 FN   ($TL0C: the compiler)
set -u
[ $# = 2 ] || { echo "usage: $0 BUILD FN" >&2; exit 2; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
IG_BUILDS=$1 METER_DIR=$T sh scripts/meter.d/input_growth.sh > "$T/m" 2>&1 || { cat "$T/m"; exit 2; }
cat "$T/m"
grep -q "^meter input_growth " "$T/m" || exit 2
if grep -q "^input_growth [^ ]* $2 " "$T/m"; then exit 1; fi
exit 0

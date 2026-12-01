#!/usr/bin/env bash
# usage: k1cmp.sh TREE OUTDIR [BASEDIR]
# Builds the five validators and the two follower builds of TREE into OUTDIR;
# with BASEDIR, cmps each against BASEDIR's build of the same name.
set -u
T=$1; O=$2; B=${3:-}
mkdir -p "$O"
cd "$T" || exit 2
build() { # name cmd...
  n=$1; shift
  env -u STATE_FILES "$@" > "$O/$n.log" 2>&1 || { echo "BUILD_FAIL $n: $(grep -m1 -o 'tl0c: error.*' "$O/$n.log")"; return 1; }
}
build v_disk3      STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh "$T/seed/tlc" "$O/v_disk3" &
build v_disk3_xe   STATE_FILES=disk3 D3_XE=1 sh scripts/node-devnet/build-validator.sh "$T/seed/tlc" "$O/v_disk3_xe" &
build v_xe_d3      STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh "$T/seed/tlc" "$O/v_xe_d3" &
build v_full       STATE_FILES=full sh scripts/node-devnet/build-validator.sh "$T/seed/tlc" "$O/v_full" &
build v_xe         STATE_FILES=xe sh scripts/node-devnet/build-validator.sh "$T/seed/tlc" "$O/v_xe" &
build f_default    sh scripts/node-follow/build.sh "$T/tests/crypto/tlc.sh" "$O/f_default" &
build f_full       STATE_FILES=full sh scripts/node-follow/build.sh "$T/tests/crypto/tlc.sh" "$O/f_full" &
wait
if [ -n "$B" ]; then
  for n in v_disk3 v_disk3_xe v_xe_d3 v_full v_xe f_default f_full; do
    if [ ! -f "$O/$n" ]; then echo "MISSING $n"; elif cmp -s "$B/$n" "$O/$n"; then echo "SAME $n"; else echo "DIFF $n"; fi
  done
fi

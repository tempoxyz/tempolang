#!/bin/sh
# run.sh BIN TAG [env...]: one builder run over the big input, its RESULT kept in OUT/TAG.res
HERE=$(cd "$(dirname "$0")" && pwd); BIN=$(realpath "$1"); TAG=$2; shift 2
OUT=${OUT:-$PWD/insns-runs}; mkdir -p $OUT
[ -n "$NBC" ] || NBC=0
cd ${BWR_DIR:-$HOME/.cache/bwr}
env TL_XE=3 TL_FULL_R3=1 TL_NB_RING=3000000 "$@" $BIN 900 0 0 0 $NBC 0 0 1 $EXTRA < ${BWR_IN:-in-a2dab15847a0} > $OUT/$TAG.out 2> $OUT/$TAG.err 3<> $OUT/$TAG.chain || { echo "run $TAG failed"; tail -3 $OUT/$TAG.err; exit 1; }
grep '^RESULT' $OUT/$TAG.out > $OUT/$TAG.res
python3 -I "$HERE/parse.py" $OUT/$TAG.res $TAG

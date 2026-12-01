#!/usr/bin/env bash
# xs_run.sh build|run SEED [env...]: xe.sh's pieces with a kept dir
set -euo pipefail
cd ~/wt/xeseam2
W=/tmp/xs/w2; mkdir -p $W; for f in a.v2 g.lines d1.bin; do [ -f $W/$f ] || cp --sparse=always /tmp/xs/w/$f $W/; done
DRV=src-tl/drivers/node_state_xe.tl
STEPS=${STEPS:-300}
if [ "$1" = build ]; then
  DRIVER=$DRV XSHIM=src-tl/tests/d3xe_full.tl nice sh tests/node/state_disk/build.sh full "$W/xf" > /dev/null &
  D3_XE=1 DRIVER=$DRV XSHIM=src-tl/tests/d3xe_seam.tl nice sh tests/node/state_disk/build.sh disk3 "$W/x3" > /dev/null &
  wait
  if [ ! -f $W/a.v2 ]; then
    V2=1 nice sh scripts/harness/build-datadir.sh "$W/dt2" > /dev/null
    sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
    python3 -I tests/store/temposb_gen.py "$W/d1.bin" "0x20c0000000000000000000000000000000000000,0x20c0000000000000000000000000000000000001,0xfeec000000000000000000000000000000000000" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
    TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$W/dt2" import "$W/a.v2" "$W/d1.bin" < "$W/g.lines" > "$W/imp.out"
  fi
  exit 0
fi
s=$2; shift 2
"$W/xf" "$STEPS" "$s" "$W/d1.bin" < "$W/g.lines" > "$W/f.out" || true
cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
rc=0
env TL_D3_STX=1 TL_D3_R3=1 "$@" "$W/x3" "$STEPS" "$s" "$W/p.v2" < "$W/g.lines" > "$W/d.out" 2> "$W/d.err" || rc=$?
echo "rc=$rc"
diff <(grep '^[GERCJ] ' "$W/f.out") <(grep '^[GERCJ] ' "$W/d.out") | head -6 || true
tail -2 $W/d.out; tail -3 $W/d.err

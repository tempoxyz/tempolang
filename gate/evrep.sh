#!/bin/bash
# evrep.sh TREE OUT N [ENV...]: build TREE's disk3 node, then run 'stager eviction R=4 seed 2' N times
set -u
T=$1; O=$2; N=$3; shift 3
W=$O/w; mkdir -p $W; cd $T
if [ ! -s $W/a.v2 ]; then
  nice sh tests/node/state_disk/build.sh full $W/sf > /dev/null || { echo BUILD_FULL_FAIL; exit 1; }
  nice sh tests/node/state_disk/build.sh disk3 $W/s3 > /dev/null || { echo BUILD_D3_FAIL; exit 1; }
  V2=1 nice sh scripts/harness/build-datadir.sh $W/dt2 > /dev/null || { echo BUILD_DT_FAIL; exit 1; }
  sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > $W/g.lines
  P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001; FE=0xfeec000000000000000000000000000000000000
  python3 -I tests/store/temposb_gen.py $W/d1.bin "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11 > /dev/null
  TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 $W/dt2 import $W/a.v2 $W/d1.bin < $W/g.lines > /dev/null
  export TL_D3_R3=0
  $W/sf 300 2 0 16 $W/d1.bin 1 < $W/g.lines > $W/f.out
fi
fail=0
for i in $(seq 1 $N); do
  cp --sparse=always $W/a.v2 $W/x$i.v2; rm -f $W/x$i.v2.wal
  rx=0
  env TL_D3_R3=1 TL_D3_STX=1 TL_D3_R3_EVICT=1 TL_D3_R3_EVALL=1 TL_D3_MERGE_K=1 TL_D3_R3_W=4 "$@" $W/s3 300 2 0 16 $W/x$i.v2 1 < $W/g.lines > $W/x$i.out 2>&1 || rx=$?
  same=1; diff <(grep -E '^[GERC] ' $W/f.out) <(grep -E '^[GERC] ' $W/x$i.out) > /dev/null || same=0
  if [ $rx != 0 ] || [ $same = 0 ]; then fail=$((fail+1)); echo "run $i rx=$rx same=$same $(grep -m1 'failed' $W/x$i.out)"; else rm -f $W/x$i.out; fi
  rm -f $W/x$i.v2 $W/x$i.v2.wal
done
echo "RESULT $fail/$N failed env=[$*]"

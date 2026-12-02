#!/bin/sh
# bis.sh SHA...: build each, then pipe arm PER=300 (TIMEOUT=360), one line per commit in bis.sum
cd ~/w3/wl; mkdir -p bis
for c in "$@"; do
  s=$(git -C ~/wt/pwe-land rev-parse --short=9 $c)
  [ -x bin/b_$s ] || sh bs.sh $s bin/b_$s > bis/b_$s.out 2>&1
  echo "built $s rc=$? $(date -u +%T)" >> bis.sum
done
for c in "$@"; do
  s=$(git -C ~/wt/pwe-land rev-parse --short=9 $c)
  D=$HOME/w3/wl/bis/$s; rm -rf $D; mkdir -p $D
  ( cd ~/wt/pwe-land; flock ~/w3/heavy.lock env -u BIN KEEP=1 W=$D VAL=$HOME/w3/wl/bin/b_$s VAL_STATE=disk3 VAL_ENV="TL_PIPE=1 TL_D3_R3=1" SPEC= STEPS=1 PER=${PER:-300} EXP=1000 CHUNK=24000 VAL_K=450 GAS_LIMIT=3000000000 TIMEOUT=${TO:-360} bash tests/node/pipe_devnet/run.sh > $D.log 2>&1; echo "rc=$?" >> $D.log )
  echo "$s $(git -C ~/wt/pwe-land log --format=%s -1 $s | cut -c1-60) | $(grep -hE 'included|chain holds' $D.log | tr '\n' ' ') $(tail -1 $D.log) $(date -u +%T)" >> bis.sum
  rm -rf $D/dd-* $D/master-* $D/*.mp $D/tx.proto $D/*.br $D/dump*.bin $D/*.exp
done
echo BISDONE >> bis.sum


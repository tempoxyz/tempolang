#!/bin/sh
# pp.sh BIN NAME "VAL_ENV": pipe_devnet lone (PER=300) under a system-wide perf record of cycles, instructions, cache-misses, dTLB-load-misses, page-faults
b=$1; n=$2; e=$3
D=$HOME/w3/wl/pd/$b-$n; rm -rf $D; mkdir -p $D
P=/usr/lib/linux-tools-6.8.0-151/perf
$P record -q -a -F 499 -e cycles -e instructions -e cache-misses -e dTLB-load-misses -e page-faults -o $D.perf.data -- sleep 100000 > $D.perf.log 2>&1 &
pp=$!
cd ~/wt/pwe-land
env -u BIN TL_PERFMAP=1 KEEP=1 W=$D VAL=$HOME/w3/wl/bin/$b VAL_STATE=disk3 VAL_ENV="$e" SPEC= STEPS=1 PER=${PER:-300} EXP=1000 CHUNK=24000 VAL_K=450 GAS_LIMIT=3000000000 TIMEOUT=900 bash tests/node/pipe_devnet/run.sh > $D.log 2>&1
echo "rc=$?" >> $D.log
kill -INT $pp; wait $pp
rm -rf $D/dd-* $D/master-* $D/*.mp $D/tx.proto $D/*.br $D/dump*.bin $D/*.exp


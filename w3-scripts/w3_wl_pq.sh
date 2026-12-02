#!/bin/sh
# pq.sh BIN NAME EVSET "VAL_ENV": pipe_devnet lone (PER=150), perf record -p on the validator (its later forks inherit), /proc schedstat samples each 0.5 s
b=$1; n=$2; ev=$3; e=$4
D=$HOME/w3/wl/pq/$b-$n; rm -rf $D; mkdir -p $D
P=/usr/lib/linux-tools-6.8.0-151/perf
( for i in $(seq 1 3000); do p=$(pgrep -xf "$HOME/w3/wl/bin/$b" | head -1); [ -z "$p" ] && p=$(pgrep -f "^$HOME/w3/wl/bin/$b( |$)" | head -1); [ -n "$p" ] && break; sleep 0.1; done; echo "pid $p" > $D.pid; exec $P record -q -F ${PF_HZ:-2999} -e $ev -p $p -o $D.perf.data ) > $D.perf.log 2>&1 &
( for i in $(seq 1 3000); do [ -s $D.pid ] && break; sleep 0.1; done; r=$(awk '{print $2}' $D.pid)
  while kill -0 $r 2>/dev/null; do t=$(date +%s.%N); for q in $r $(pgrep -P $r); do s=$(cat /proc/$q/schedstat 2>/dev/null) && echo "$t $q $(awk '{print $1}' /proc/$q/stat 2>/dev/null | head -0)$s $(grep -h ctxt_switches /proc/$q/status 2>/dev/null | awk '{printf "%s ", $2}') $(awk '{print $10, $12}' /proc/$q/stat 2>/dev/null)"; done; sleep 0.5; done ) > $D.sched 2>/dev/null &
cd ~/wt/pwe-land
env -u BIN TL_PERFMAP=1 KEEP=1 W=$D VAL=$HOME/w3/wl/bin/$b VAL_STATE=disk3 VAL_ENV="$e" SPEC= STEPS=1 PER=${PER:-150} EXP=1000 CHUNK=24000 VAL_K=450 GAS_LIMIT=3000000000 TIMEOUT=900 bash tests/node/pipe_devnet/run.sh > $D.log 2>&1
echo "rc=$?" >> $D.log
sleep 3; pkill -INT -f "record -q -F .* -o $D.perf.data"; sleep 2
rm -rf $D/dd-* $D/master-* $D/*.mp $D/tx.proto $D/*.br $D/dump*.bin $D/*.exp


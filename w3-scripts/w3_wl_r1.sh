#!/bin/sh
cd ~/w3/wl; S=r1.sum
sh bs.sh 218e5ab83 bin/m > b_m.out 2>&1; echo "build rc=$? $(date -u +%T)" >> $S
B="TL_PIPE=1 TL_D3_R3=1"
for a in "pipe|$B" "pwe|$B TL_D3_PW=1 TL_D3_PWE=1" "pwe2|$B TL_D3_PW=1 TL_D3_PWE=1" "pipe2|$B"; do
  n=${a%%|*}; e=${a#*|}; sh pp.sh m $n "$e"; echo "$n $(tail -1 pd/m-$n.log) $(date -u +%T)" >> $S
done
echo R1DONE >> $S

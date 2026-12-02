#!/bin/sh
cd ~/w3/wl; S=r3.sum
B="TL_PIPE=1 TL_D3_R3=1"
for r in 1 2 3; do
for a in "pipe|$B" "pwe|$B TL_D3_PW=1 TL_D3_PWE=1"; do
  n=${a%%|*}; e=${a#*|}; sh pq.sh m $n-c$r cycles,instructions "$e"; echo "$n-c$r $(tail -1 pq/m-$n-c$r.log) $(date -u +%T)" >> $S
  sh pq.sh m $n-m$r cache-misses,dTLB-load-misses "$e"; echo "$n-m$r $(tail -1 pq/m-$n-m$r.log) $(date -u +%T)" >> $S
done; done
echo R3DONE >> $S


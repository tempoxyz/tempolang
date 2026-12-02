#!/bin/sh
cd ~/w3/wl; S=r2.sum
B="TL_PIPE=1 TL_D3_R3=1"
for a in "pipe|$B" "pwe|$B TL_D3_PW=1 TL_D3_PWE=1"; do
  n=${a%%|*}; e=${a#*|}; sh pq.sh m $n cycles "$e"; echo "$n $(tail -1 pq/m-$n.log) $(date -u +%T)" >> $S
done
echo R2DONE >> $S


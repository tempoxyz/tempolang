#!/bin/sh
cd ~/w3/wl; S=r5.sum
B="TL_PIPE=1 TL_D3_R3=1"
export PF_X="-F 1999 -g"
for r in 1 2; do
for a in "pipe-g$r|$B" "pwe-g$r|$B TL_D3_PW=1 TL_D3_PWE=1"; do
  n=${a%%|*}; e=${a#*|}; sh pq2.sh m $n cycles "$e"; echo "$n $(tail -1 pq/m-$n.log) $(date -u +%T)" >> $S
done; done
echo R5DONE >> $S


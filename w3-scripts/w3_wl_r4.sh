#!/bin/sh
cd ~/w3/wl; S=r4.sum
B="TL_PIPE=1 TL_D3_R3=1"
export PF_X="-c 1 -g --switch-events"
for a in "pwe-s1|$B TL_D3_PW=1 TL_D3_PWE=1" "pipe-s1|$B" "pwepin-s1|$B TL_D3_PW=1 TL_D3_PWE=1 TL_D3_PWPIN=1"; do
  n=${a%%|*}; e=${a#*|}; sh pq2.sh m $n context-switches "$e"; echo "$n $(tail -1 pq/m-$n.log) $(date -u +%T)" >> $S
done
echo R4DONE >> $S


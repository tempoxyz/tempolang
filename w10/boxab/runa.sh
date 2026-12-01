#!/bin/bash
# config (a): xe in memory, bloat1gf, 150k, interleaved A/B (order alternating), pad cycling, loads only (VERIFY=0), verified after
cd ~/A
ENVS="TL_XE_SRC=1 TL_RPCW=8 TL_XE=3 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1 DURATION=${DUR:-30} TPS=150000 MEM_CAP=24G CPUS=0-7"
pads=(0 544 2736 2992 0 544 2736 2992)
for i in $(seq ${R0:-1} ${NR:-6}); do
  p=${pads[$((i-1))]}
  if [ $((i % 2)) = 1 ]; then ord="A B"; else ord="B A"; fi
  for X in $ord; do
    t=xa-r$i-$X-p$p
    echo "$(date -u +%T) start $t" >> ~/runa.log
    sudo -E env VERIFY=0 DS=bloat1gf bash scripts/engine/xe_box.sh run $t ~/bund/xe-$X-$p $ENVS > ~/runlogs/$t.log 2>&1
    echo "$(date -u +%T) end $t rc=$?" >> ~/runa.log
  done
done
echo "$(date -u +%T) DONE" >> ~/runa.log

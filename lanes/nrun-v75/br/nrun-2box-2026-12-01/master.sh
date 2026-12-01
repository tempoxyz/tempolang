#!/bin/sh
# master.sh: after chain.sh's SETUPDONE: governor, clock gate, then NRUN=1 loads interleaved disk3 / xe over disk3
L=/home/ubuntu/master.log
until grep -q -E 'SETUPDONE|FAIL' /home/ubuntu/chain.log; do sleep 10; done
grep -q SETUPDONE /home/ubuntu/chain.log || { echo SETUPFAILED >> $L; exit 1; }
cd /home/ubuntu/tempolang
. /home/ubuntu/env.sh
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > $g; done
sort /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor | uniq -c > /home/ubuntu/governor.txt
echo "$(date -u +%T) gate" >> $L
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate.txt 2>&1; tail -3 /home/ubuntu/gate.txt >> $L
for spec in ${RUNS:-d1:tl-disk3 x1:tl-xe-d3 d2:tl-disk3 x2:tl-xe-d3 d3:tl-disk3 x3:tl-xe-d3}; do
  tag=${spec%%:*}-n1; b=/home/ubuntu/tlbin/${spec#*:}
  [ -f /home/ubuntu/STOP ] && break
  echo "$(date -u +%T) run $tag" >> $L
  sh /home/ubuntu/tools/drive.sh $tag 1 $b >> /home/ubuntu/all.log 2>&1
  echo "$(date -u +%T) done $tag $(cat /home/ubuntu/res/$tag/final.txt 2>/dev/null)" >> $L
done
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate2.txt 2>&1; tail -3 /home/ubuntu/gate2.txt >> $L
echo "$(date -u +%T) MASTERDONE" >> $L

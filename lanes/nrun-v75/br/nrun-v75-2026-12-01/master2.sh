#!/bin/sh
# master2.sh (box T): after chain.sh's SETUPDONE: governor, clock gate, then 12 loads interleaved
# disk3 NRUN=0, disk3 NRUN=1, xe-over-disk3 NRUN=0, xe NRUN=1, three rounds; gate again at the end.
L=/home/ubuntu/master.log
until grep -q -E 'SETUPDONE|FAIL' /home/ubuntu/chain.log; do sleep 10; done
grep -q SETUPDONE /home/ubuntu/chain.log || { echo SETUPFAILED >> $L; exit 1; }
cd /home/ubuntu/tempolang
. /home/ubuntu/env.sh
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > $g; done
sort /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor | uniq -c > /home/ubuntu/governor.txt
echo "$(date -u +%T) gate" >> $L
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate.txt 2>&1; tail -3 /home/ubuntu/gate.txt >> $L
for r in 1 2 3; do
  for spec in d:0:tl-disk3 d:1:tl-disk3 x:0:tl-xe-d3 x:1:tl-xe-d3; do
    p=${spec%%:*}; rest=${spec#*:}; arm=${rest%%:*}; b=/home/ubuntu/tlbin/${rest#*:}
    tag=$p$r-n$arm
    [ -f /home/ubuntu/STOP ] && break 2
    echo "$(date -u +%T) run $tag" >> $L
    sh /home/ubuntu/tools/drive.sh $tag $arm $b >> /home/ubuntu/all.log 2>&1
    echo "$(date -u +%T) done $tag $(cat /home/ubuntu/res/$tag/final.txt 2>/dev/null)" >> $L
  done
done
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate2.txt 2>&1; tail -3 /home/ubuntu/gate2.txt >> $L
echo "$(date -u +%T) MASTERDONE" >> $L

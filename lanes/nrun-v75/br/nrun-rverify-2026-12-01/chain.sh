#!/bin/sh
. /home/ubuntu/env.sh
cd /home/ubuntu/tempolang
L=/home/ubuntu/chain.log
echo "$(date -u +%T) prep" >> $L
sh scripts/storage/stage100.sh prep >> $L 2>&1 || { echo PREPFAIL >> $L; exit 1; }
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > $g; done
echo "$(date -u +%T) governors: $(sort /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor | uniq -c | tr '\n' ' ')" >> $L
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate.txt 2>&1
echo "$(date -u +%T) data" >> $L
sh scripts/storage/stage100.sh data >> $L 2>&1 || { echo DATAFAIL >> $L; exit 1; }
echo "$(date -u +%T) import + rust base" >> $L
( bash scripts/verify/rust_replay.sh base > /home/ubuntu/rrbase.log 2>&1; echo "$(date -u +%T) RRBASE rc=$?" >> $L ) &
GROUP=imp10 AXES=import CPUS=0-7 MEM_CAP=24G COLD=1 sh scripts/storage/stage100.sh import tempolang@disk3 >> $L 2>&1 || { echo IMPFAIL >> $L; exit 1; }
echo "$(date -u +%T) SETUPDONE" >> $L
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate2.txt 2>&1
# loads: tag arm bundle store
for spec in v1-d3n1:1:tl-disk3 v2-xen1:1:tl-xe-d3 v3-d3n0:0:tl-disk3; do
  tag=${spec%%:*}; r=${spec#*:}; arm=${r%%:*}; b=${r#*:}
  echo "$(date -u +%T) run $tag" >> /home/ubuntu/all.log
  sh /home/ubuntu/tools/drive.sh $tag $arm /home/ubuntu/tlbin/$b 1 >> /home/ubuntu/all.log 2>&1
  echo "$(date -u +%T) done $tag" >> /home/ubuntu/all.log
done
echo ALLDONE >> /home/ubuntu/all.log
wait
echo "$(date -u +%T) ALLSETUP" >> $L

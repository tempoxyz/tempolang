#!/bin/sh
# master.sh: after chain.sh's SETUPDONE: clock gate, run 1 (disk3, d1..d6), gate, run 2 (xe over disk3, x1..x6)
L=/home/ubuntu/master.log
until grep -q -E 'SETUPDONE|FAIL' /home/ubuntu/chain.log; do sleep 10; done
grep -q SETUPDONE /home/ubuntu/chain.log || { echo SETUPFAILED >> $L; exit 1; }
cd /home/ubuntu/tempolang
. /home/ubuntu/env.sh
echo "$(date -u +%T) gate" >> $L
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate.txt 2>&1; tail -3 /home/ubuntu/gate.txt >> $L
echo "$(date -u +%T) run1" >> $L
ORDER="0 1 1 0 0 1" BUNDLE=/home/ubuntu/tlbin/tl-disk3 PFX=d sh /home/ubuntu/tools/all.sh
[ -f /home/ubuntu/STOP ] && exit 0
echo "$(date -u +%T) gate2" >> $L
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate2.txt 2>&1; tail -3 /home/ubuntu/gate2.txt >> $L
echo "$(date -u +%T) run2" >> $L
ORDER="0 1 1 0 0 1" BUNDLE=/home/ubuntu/tlbin/tl-xe-d3 PFX=x sh /home/ubuntu/tools/all.sh
echo "$(date -u +%T) MASTERDONE" >> $L

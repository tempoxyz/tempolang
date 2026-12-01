#!/bin/sh
# master3.sh: after chain3's SETUPDONE: clock gate, run 3 (disk3, WORKLOAD=disk LOAD_DROP=1, bloat100gfs), ORDER from env
L=/home/ubuntu/master.log
until grep -q -E 'SETUPDONE|FAIL' /home/ubuntu/chain.log; do sleep 10; done
grep -q SETUPDONE /home/ubuntu/chain.log || { echo SETUPFAILED >> $L; exit 1; }
cd /home/ubuntu/tempolang
. /home/ubuntu/env.sh
echo "$(date -u +%T) gate" >> $L
bash scripts/engine/xe_box.sh gate > /home/ubuntu/gate.txt 2>&1; tail -3 /home/ubuntu/gate.txt >> $L
echo "$(date -u +%T) run3" >> $L
DS=bloat100gfs SIGNABLE=4000000 WORKLOAD=disk ORDER="${ORDER3:-0 1 1 0 0 1}" BUNDLE=/home/ubuntu/tlbin/tl-disk3 PFX=g sh /home/ubuntu/tools/all.sh
echo "$(date -u +%T) MASTERDONE" >> $L

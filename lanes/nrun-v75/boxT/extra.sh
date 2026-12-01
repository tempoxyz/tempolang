#!/bin/sh
# extra.sh: after master2's MASTERDONE, rerun disk3 NRUN=0 once (d4-n0): d1-n0 ran under schedutil (master2's governor write needed sudo; fixed 23:02:57)
L=/home/ubuntu/master.log
until grep -q MASTERDONE $L; do sleep 10; done
[ -f /home/ubuntu/STOP ] && exit 0
echo "$(date -u +%T) run d4-n0" >> $L
sh /home/ubuntu/tools/drive.sh d4-n0 0 /home/ubuntu/tlbin/tl-disk3 >> /home/ubuntu/all.log 2>&1
echo "$(date -u +%T) done d4-n0 $(cat /home/ubuntu/res/d4-n0/final.txt 2>/dev/null)" >> $L
echo "$(date -u +%T) EXTRADONE" >> $L

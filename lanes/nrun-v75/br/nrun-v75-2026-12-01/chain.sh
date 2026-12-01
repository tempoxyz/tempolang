#!/bin/sh
. /home/ubuntu/env.sh
cd /home/ubuntu/tempolang
L=/home/ubuntu/chain.log
echo "$(date -u +%T) prep" >> $L
sh scripts/storage/stage100.sh prep >> $L 2>&1 || { echo PREPFAIL >> $L; exit 1; }
echo "$(date -u +%T) data" >> $L
sh scripts/storage/stage100.sh data >> $L 2>&1 || { echo DATAFAIL >> $L; exit 1; }
echo "$(date -u +%T) import" >> $L
GROUP=imp75 AXES=import CPUS=0-7 MEM_CAP=24G COLD=1 sh scripts/storage/stage100.sh import tempolang@disk3 >> $L 2>&1 || { echo IMPFAIL >> $L; exit 1; }
echo "$(date -u +%T) SETUPDONE" >> $L

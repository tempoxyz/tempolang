#!/bin/sh
# chain3.sh: 100 GiB disk mode setup (docs/engine/disk_budget.md section 3, Reproduce): prep with the fast-signers txgen, bloat100gfs, disk3 import
. /home/ubuntu/env.sh
export TXGEN_REF=f31f04b68fbebf8e9d09bc9ec2df828f7cfdf6ae
export DS=bloat100gfs SIZE_MIB=102400 BLOAT_BALANCE=16777215 SIGNABLE=4000000 TXGEN_PATCH=scripts/storage/txgen-fast-signers.patch
cd /home/ubuntu/tempolang
L=/home/ubuntu/chain.log
echo "$(date -u +%T) prep" >> $L
sh scripts/storage/stage100.sh prep tempolang@disk3 >> $L 2>&1 || { echo PREPFAIL >> $L; exit 1; }
echo "$(date -u +%T) data" >> $L
sh scripts/storage/stage100.sh data >> $L 2>&1 || { echo DATAFAIL >> $L; exit 1; }
echo "$(date -u +%T) import" >> $L
GROUP=imp100 AXES=import CPUS=0-7 MEM_CAP=24G COLD=1 sh scripts/storage/stage100.sh import tempolang@disk3 >> $L 2>&1 || { echo IMPFAIL >> $L; exit 1; }
echo "$(date -u +%T) SETUPDONE" >> $L

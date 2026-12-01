#!/bin/bash
# r2prep.sh (box R2): prep (bins, disk) and build-rrp; the base arrives from R (xfer.py), then check-base --root here
. /home/ubuntu/env.sh
cd /home/ubuntu/tempolang
L=/home/ubuntu/rprep.log
echo "$(date -u +%T) prep" >> $L
sh scripts/storage/stage100.sh prep >> /home/ubuntu/prep.log 2>&1 || { echo PREPFAIL >> $L; exit 1; }
echo "$(date -u +%T) rrp" >> $L
SD=$SD bash scripts/verify/rust_replay.sh build-rrp > /home/ubuntu/rrp.log 2>&1; echo "$(date -u +%T) RRPDONE rc=$?" >> $L

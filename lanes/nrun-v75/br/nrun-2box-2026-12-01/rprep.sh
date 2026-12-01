#!/bin/bash
# rprep.sh (box R): prep + data of bloat75gf, then Rust 1.19.0 base import (stock tempo-reth), build-rrp in parallel
. /home/ubuntu/env.sh
cd /home/ubuntu/tempolang
L=/home/ubuntu/rprep.log
echo "$(date -u +%T) prep" >> $L
sh scripts/storage/stage100.sh prep >> /home/ubuntu/prep.log 2>&1 || { echo PREPFAIL >> $L; exit 1; }
echo "$(date -u +%T) data" >> $L
( cd /home/ubuntu/tlmain && SD=$SD bash scripts/verify/rust_replay.sh build-rrp > /home/ubuntu/rrp.log 2>&1; echo "$(date -u +%T) RRPDONE rc=$?" >> $L ) &
sh scripts/storage/stage100.sh data >> /home/ubuntu/data.log 2>&1 || { echo DATAFAIL >> $L; exit 1; }
echo "$(date -u +%T) base" >> $L
cd /home/ubuntu/tlmain
DS=bloat75gf RETH=$SD/bin/tempo-reth bash scripts/verify/rust_replay.sh base > /home/ubuntu/base.log 2>&1; echo "$(date -u +%T) BASEDONE rc=$?" >> $L
wait

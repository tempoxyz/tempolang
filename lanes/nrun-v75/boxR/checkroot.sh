#!/bin/bash
# checkroot.sh: once the base is in place (BASEDONE rc=0 on R, or /home/ubuntu/BASEIN on R2) and build-rrp is done:
# RR_INCR=1 check-base --root; BASEOK when it passes
. /home/ubuntu/env.sh
L=/home/ubuntu/rrgo.log
until { grep -q 'BASEDONE' /home/ubuntu/rprep.log || [ -f /home/ubuntu/BASEIN ]; } && grep -q RRPDONE /home/ubuntu/rprep.log; do sleep 10; done
grep -q 'RRPDONE rc=0' /home/ubuntu/rprep.log || { echo "$(date -u +%T) RRPFAIL" >> $L; exit 1; }
[ -f /home/ubuntu/BASEIN ] || grep -q 'BASEDONE rc=0' /home/ubuntu/rprep.log || { echo "$(date -u +%T) BASEFAIL" >> $L; exit 1; }
cd /home/ubuntu/tempolang
echo "$(date -u +%T) check-base --root start" >> $L
DS=bloat75gf RR_INCR=1 RETH=$SD/bin/tempo-1.19.0-rrp bash scripts/verify/rust_replay.sh check-base --root /home/ubuntu/cbroot > /home/ubuntu/checkroot.log 2>&1; rc=$?
echo "$(date -u +%T) check-base --root rc=$rc $(tail -1 /home/ubuntu/checkroot.log)" >> $L
[ $rc = 0 ] && touch /home/ubuntu/BASEOK

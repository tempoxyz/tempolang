#!/usr/bin/env bash
cd ~/wt/xeseam2
L=$1
g() { local name=$1; shift; local t0=$SECONDS; if "$@" > /tmp/xs/gate_$name.log 2>&1; then echo "PASS $name $((SECONDS - t0))s" >> $L; else echo "FAIL $name $((SECONDS - t0))s (log /tmp/xs/gate_$name.log)" >> $L; fi; }
: > $L
g dix env GROUP=drivers ONLY=d3e_dix nice bash scripts/test.sh
g disk_store env GROUP=disk,store nice bash scripts/test.sh
g run_d3 nice bash tests/node/state_disk3/run.sh 2 300
g v3_rt nice bash tests/store/v3_rt.sh
g bugrev nice sh tests/bugrev/run.sh xe_reject_undo_tip xe_slot_owner_xo
echo DONE >> $L

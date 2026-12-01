#!/usr/bin/env bash
# xs_gates.sh: the push gates for the xeseam worktree; one line per gate
cd ~/wt/xeseam2
L=/tmp/xs/gates.log; : > $L
g() { local name=$1; shift; local t0=$SECONDS; if "$@" > /tmp/xs/gate_$name.log 2>&1; then echo "PASS $name $((SECONDS - t0))s" >> $L; else echo "FAIL $name $((SECONDS - t0))s (log /tmp/xs/gate_$name.log)" >> $L; fi; }
g bootstrap nice sh scripts/bootstrap.sh
g scorecard nice sh scripts/scorecard.sh --check
g meter nice sh scripts/meter.sh --check
g validator env STATE_FILES=disk3 nice sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/xs/val3
g validator_xe env D3_XE=1 STATE_FILES=disk3 nice sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/xs/val3xe
g dix env GROUP=drivers ONLY=d3e_dix nice bash scripts/test.sh
g disk_store env GROUP=disk,store nice bash scripts/test.sh
g run_d3 nice bash tests/node/state_disk3/run.sh 2 300
g xe nice bash tests/node/state_disk3/xe.sh 2 300
g v3_rt nice bash tests/store/v3_rt.sh
g bugrev nice sh tests/bugrev/run.sh xe_reject_undo_tip xe_slot_owner_xo
echo DONE >> $L

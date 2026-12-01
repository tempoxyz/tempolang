#!/usr/bin/env bash
cd ~/wt/xeseam2
L=$1
g() { local name=$1; shift; local t0=$SECONDS; if "$@" > /tmp/xs/gate_$name.log 2>&1; then echo "PASS $name $((SECONDS - t0))s" >> $L; else echo "FAIL $name $((SECONDS - t0))s (log /tmp/xs/gate_$name.log)" >> $L; fi; }
: > $L
g bootstrap nice sh scripts/bootstrap.sh
g scorecard nice sh scripts/scorecard.sh --check
g meter nice sh scripts/meter.sh --check
g validator env STATE_FILES=disk3 nice sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/xs/val3
g validator_xe env D3_XE=1 STATE_FILES=disk3 nice sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/xs/val3xe
echo DONE >> $L

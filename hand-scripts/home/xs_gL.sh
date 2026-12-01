#!/usr/bin/env bash
cd ~/wt/xeseam2
L=$1
g() { local name=$1; shift; local t0=$SECONDS; if "$@" > /tmp/xs/gate_$name.log 2>&1; then echo "PASS $name $((SECONDS - t0))s" >> $L; else echo "FAIL $name $((SECONDS - t0))s (log /tmp/xs/gate_$name.log)" >> $L; fi; }
: > $L
g meter nice sh scripts/meter.sh --check
g dix env GROUP=drivers ONLY=d3e_dix nice bash scripts/test.sh
echo DONE >> $L

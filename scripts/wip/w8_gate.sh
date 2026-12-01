#!/bin/bash
# W8 gate: gate.sh <repo dir> <log dir> [p2]
R=$1; L=$2; P2=$3
cd $R || exit 1
mkdir -p $L; rm -f $L/*
B=$L/bin; mkdir -p $B
git rev-parse HEAD > $L/head; git rev-parse origin/main > $L/main
step() { n=$1; shift; s=$SECONDS; if "$@" > $L/$n.log 2>&1; then echo "PASS $n $((SECONDS-s))s" >> $L/summary; else echo "FAIL $n $((SECONDS-s))s" >> $L/summary; fi; }
step bootstrap sh scripts/bootstrap.sh
step scorecard sh scripts/scorecard.sh --check
step meter sh scripts/meter.sh --check
step val_disk3 env STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc $B/d3
step val_disk3_d3xe env STATE_FILES=disk3 D3_XE=1 sh scripts/node-devnet/build-validator.sh seed/tlc $B/d3x
step val_xe_d3 env STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc $B/xed3
step val_xe_d3_x0 env STATE_FILES=xe XE_COLD=disk3 D3_XE=0 sh scripts/node-devnet/build-validator.sh seed/tlc $B/x0
step val_xe env STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc $B/xe
step xe_sh bash tests/node/state_disk3/xe.sh
step v3_rt bash tests/store/v3_rt.sh
step r3_dst sh tests/store/r3_dst.sh
step state_disk3 env TL_V2_RECHECK=1 bash tests/node/state_disk3/run.sh 2 300
PB=${PB:-82}
step p2knob_devnet env VPORT=${PB}90 FPORT=${PB}91 VRPC=1${PB}90 FRPC=1${PB}91 XPORT=1${PB}92 XRPC=1${PB}93 KEEP=1 W=$L/pd VAL_STATE=xe_d3 VAL_ENV="TL_XE=3 TL_XE_SRC=0 TL_XE_D3P2=1 TL_D3H_CHECK=1" STEPS="1 2 4" bash tests/node/pipe_devnet/run.sh
grep -h 'TL_XE_D3P2 regions before the open' -r $L/pd 2>/dev/null | sort | uniq -c | head -3 >> $L/summary
echo DONE >> $L/summary

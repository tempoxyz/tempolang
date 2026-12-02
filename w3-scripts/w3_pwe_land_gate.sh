#!/bin/sh
L=$HOME/w3/pwlg/g4; rm -rf $L; mkdir -p $L; cd ~/wt/pwe-land
git rev-parse HEAD > $L/head; git rev-parse HEAD~4 > $L/base
run() { n=$1; shift; s=$(date +%s); "$@" > $L/$n.log 2>&1; rc=$?; echo "$n rc=$rc $(( $(date +%s) - s ))s" >> $L/summary; }
env -u BIN sh scripts/bootstrap.sh --update > $L/bsu.log 2>&1; echo "bsu rc=$?" >> $L/summary
run scorecard env -u BIN sh scripts/scorecard.sh --check &
p1=$!
run meter env -u BIN sh scripts/meter.sh --check &
p2=$!
run bootstrap env -u BIN sh scripts/bootstrap.sh &
p3=$!
wait $p1 $p2 $p3
run bp /usr/bin/env -u BIN /bin/sh tests/node/tlnet/bp.sh seed/tlc
run ps_d3w env -u BIN -u TLNET_BIN VAL_STATE=disk3 VAL_ENV="TL_PIPE=1 TL_D3_PW=1 TL_D3_PWSEL=2" sh tests/node/tlnet/pipe_spec.sh seed/tlc
run ps_pwe env -u BIN -u TLNET_BIN VAL_STATE=disk3 VAL_ENV="TL_PIPE=1 TL_D3_PW=1 TL_D3_PWE=1" sh tests/node/tlnet/pipe_spec.sh seed/tlc
run ps_pwpin env -u BIN -u TLNET_BIN VAL_STATE=disk3 VAL_ENV="TL_PIPE=1 TL_D3_PW=1 TL_D3_PWE=1 TL_D3_PWPIN=1" sh tests/node/tlnet/pipe_spec.sh seed/tlc
git status --short > $L/status
echo ALLDONE >> $L/summary


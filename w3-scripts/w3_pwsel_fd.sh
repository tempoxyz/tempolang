#!/bin/sh
L=$HOME/w3/pwsg/fd; rm -rf $L; mkdir -p $L; cd ~/wt/pwsel-land
git rev-parse HEAD > $L/head; git rev-parse HEAD~9 > $L/base
run() { n=$1; shift; s=$(date +%s); "$@" > $L/$n.log 2>&1; rc=$?; echo "$n rc=$rc $(( $(date +%s) - s ))s" >> $L/summary; }
run scorecard env -u BIN sh scripts/scorecard.sh --check &
run meter env -u BIN sh scripts/meter.sh --check &
run bootstrap env -u BIN sh scripts/bootstrap.sh &
wait
run bp /usr/bin/env -u BIN /bin/sh tests/node/tlnet/bp.sh seed/tlc
run ps_d3w env -u BIN -u TLNET_BIN VAL_STATE=disk3 VAL_ENV="TL_PIPE=1 TL_D3_PW=1 TL_D3_PWSEL=2" sh tests/node/tlnet/pipe_spec.sh seed/tlc
echo ALLDONE >> $L/summary

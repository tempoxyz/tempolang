#!/bin/sh
L=$HOME/w3/pwlg/g2; rm -rf $L; mkdir -p $L; cd ~/wt/pwe-land
git rev-parse HEAD > $L/head
(env -u BIN sh scripts/scorecard.sh --check > $L/scorecard.log 2>&1; echo "sc rc=$?" >> $L/summary) & p1=$!
(env -u BIN sh scripts/meter.sh --check > $L/meter.log 2>&1; echo "meter rc=$?" >> $L/summary) & p2=$!
wait $p1 $p2
git status --short > $L/status
echo ALLDONE >> $L/summary

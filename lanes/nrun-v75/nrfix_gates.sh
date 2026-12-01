#!/bin/sh
# usage: gates.sh NAME CMD...
cd /home/hand/wt/nrfix
D=/home/hand/nrfix_gates; mkdir -p $D
run() { n=$1; shift; s=$(date +%s); "$@" > $D/$n.log 2>&1; rc=$?; e=$(date +%s); echo "$n rc=$rc $((e - s))s :: $(tail -n 1 $D/$n.log)" >> $D/summary; }
case "$1" in
A) run bootstrap sh scripts/bootstrap.sh; run meter sh scripts/meter.sh --check; run scorecard sh scripts/scorecard.sh --check; run lint sh scripts/lint-tree.sh ;;
B) run v2_dst sh tests/store/v2_dst.sh; run v2g sh tests/store/v2g.sh; run v2_kill sh tests/store/v2_kill.sh; run v3_r3p sh tests/store/v3_r3p.sh; run v2_root sh tests/store/v2_root.sh; run v2_dx sh tests/store/v2_dx.sh ;;
D) run v2_dst sh tests/store/v2_dst.sh ;;
E) run v2g sh tests/store/v2g.sh; run v2_dx sh tests/store/v2_dx.sh; run state_disk3_nrun env NRUN_ONLY=1 bash tests/node/state_disk3/run.sh ;;
C) run state_disk3 bash tests/node/state_disk3/run.sh ;;
esac
echo "$1 done" >> $D/summary


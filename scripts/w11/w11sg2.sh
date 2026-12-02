#!/bin/bash
cd ~/repos/tempoxyz/tempolang
echo "head $(git rev-parse HEAD)"
sh scripts/meter.sh --check > /tmp/sg2_meter.txt 2>&1; echo "meter rc=$?"; grep FAIL /tmp/sg2_meter.txt | head -3
echo "xe spre+check: $(TL_D3H_SPRE=1 TL_X3_HKR=1 TL_D3H_CHECK=1 bash tests/node/state_disk3/xe.sh 2>&1 | grep -E 'error|^FAIL|passed, ' | tail -2 | tr '\n' ' ')"; pkill -f '/x3 '
echo "xe off: $(bash tests/node/state_disk3/xe.sh 2>&1 | grep -E 'error|^FAIL|passed, ' | tail -2 | tr '\n' ' ')"; pkill -f '/x3 '
rm -rf /tmp/xd3s; KEEP=1 W=/tmp/xd3s VAL_STATE=xe_d3 VAL_ENV="TL_XE=3 TL_XE_SRC=0 TL_V3_PF=4 TL_D3H_CHECK=1 TL_V3_RT_MIB=32 TL_D3H_WAIT=1 TL_X3_HKR=1 TL_D3H_SPRE=1" STEPS="1 2 4" bash tests/node/pipe_devnet/run.sh > /tmp/xd3s.log 2>&1; echo "xe_d3h rc=$? ok=$(grep -c '^ok ' /tmp/xd3s.log) fail=$(grep -c '^FAIL' /tmp/xd3s.log)"
sh scripts/scorecard.sh --check > /dev/null 2>&1; echo "scorecard rc=$?"
sh scripts/lint-tree.sh > /dev/null 2>&1; echo "lint rc=$?"
echo SG2DONE

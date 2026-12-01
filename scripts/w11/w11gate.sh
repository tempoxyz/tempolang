#!/bin/bash
cd ~/repos/tempoxyz/tempolang
echo "head $(git rev-parse HEAD)"
sh scripts/meter.sh --check > /tmp/g_meter.txt 2>&1; echo "meter rc=$?"; grep -iE 'fail|red|over' /tmp/g_meter.txt | head -8
sh scripts/scorecard.sh --check > /tmp/g_sc.txt 2>&1; echo "scorecard rc=$?"; tail -3 /tmp/g_sc.txt
sh scripts/lint-tree.sh > /tmp/g_lint.txt 2>&1; echo "lint rc=$?"; tail -2 /tmp/g_lint.txt
echo "sdefer xe: $(TL_D3S_SDEFER=1 bash tests/node/state_disk3/xe.sh 2>&1 | grep -E '^FAIL|passed, ' | tail -3 | tr '\n' ' ')"
bash scripts/test.sh > /tmp/g_test.txt 2>&1; echo "test rc=$?"; grep -E '^FAIL|failed' /tmp/g_test.txt | grep -v ' 0 failed' | head -10; tail -4 /tmp/g_test.txt
echo GATEDONE

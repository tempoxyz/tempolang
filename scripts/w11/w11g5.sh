#!/bin/bash
cd ~/repos/tempoxyz/tempolang
echo "head $(git rev-parse HEAD) on $(git rev-parse origin/main)"
sh scripts/meter.sh --check > /tmp/g5_meter.txt 2>&1; echo "meter rc=$?"; grep -E 'FAIL' /tmp/g5_meter.txt | head -5
sh scripts/scorecard.sh --check > /tmp/g5_sc.txt 2>&1; echo "scorecard rc=$?"; tail -1 /tmp/g5_sc.txt
sh scripts/lint-tree.sh > /tmp/g5_lint.txt 2>&1; echo "lint rc=$?"
bash tests/store/v3_r3p.sh > /tmp/g5_r3p.txt 2>&1; echo "v3_r3p rc=$?"; grep -E 'canary 6|v3_r3p: ok|FAIL' /tmp/g5_r3p.txt | tail -3
echo "d3 xe: $(bash tests/node/state_disk3/xe.sh 2>&1 | grep -E '^FAIL|passed, ' | tail -3 | tr '\n' ' ')"
echo "d3 evict: $(EVICT_ONLY=1 bash tests/node/state_disk3/run.sh 2>&1 | grep -E '^FAIL|passed, ' | tail -3 | tr '\n' ' ')"
echo "d3 run: $(bash tests/node/state_disk3/run.sh 2>&1 | grep -E '^FAIL|passed, ' | tail -4 | tr '\n' ' ')"
echo G5DONE

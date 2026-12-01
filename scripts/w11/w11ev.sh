#!/bin/bash
cd ~/repos/tempoxyz/tempolang
echo "head $(git rev-parse HEAD)"
for i in 1 2 3 4 5; do echo "pass $i: $(EVICT_ONLY=1 bash tests/node/state_disk3/run.sh 2>&1 | grep -E '^FAIL|passed, ' | tail -4 | tr '\n' ' ')"; done
echo EVDONE

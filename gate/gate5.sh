#!/bin/bash
cd ~/repos/tempoxyz/tempolang
[ "$(git rev-parse HEAD)" = "$(cat ~/g5_head)" ] || { echo HEAD_MOVED > ~/g5_done; exit 1; }
( sh scripts/meter.sh --check > ~/g5_meter.out 2>&1; echo rc=$? >> ~/g5_meter.out ) &
( sh scripts/scorecard.sh --check > ~/g5_score.out 2>&1; echo rc=$? >> ~/g5_score.out ) &
( sh scripts/lint-tree.sh > ~/g5_lint.out 2>&1; echo rc=$? >> ~/g5_lint.out
  env EVICT_ONLY=1 bash tests/node/state_disk3/run.sh 2 300 > ~/g5_sd3.out 2>&1; echo rc=$? >> ~/g5_sd3.out
  sh tests/store/r3_dst.sh > ~/g5_r3.out 2>&1; echo rc=$? >> ~/g5_r3.out ) &
wait
echo ALL_DONE > ~/g5_done

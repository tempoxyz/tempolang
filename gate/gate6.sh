#!/bin/bash
cd ~/repos/tempoxyz/tempolang
[ "$(git rev-parse HEAD)" = "$(cat ~/g6_head)" ] || { echo HEAD_MOVED > ~/g6_done; exit 1; }
( sh scripts/meter.sh --check > ~/g6_meter.out 2>&1; echo rc=$? >> ~/g6_meter.out ) &
( sh scripts/scorecard.sh --check > ~/g6_score.out 2>&1; echo rc=$? >> ~/g6_score.out ) &
( sh scripts/lint-tree.sh > ~/g6_lint.out 2>&1; echo rc=$? >> ~/g6_lint.out
  sh scripts/bootstrap.sh > ~/g6_boot.out 2>&1; echo rc=$? >> ~/g6_boot.out
  env EVICT_ONLY=1 bash tests/node/state_disk3/run.sh 2 300 > ~/g6_sd3.out 2>&1; echo rc=$? >> ~/g6_sd3.out
  sh tests/store/r3_dst.sh > ~/g6_r3.out 2>&1; echo rc=$? >> ~/g6_r3.out ) &
wait
echo ALL_DONE > ~/g6_done

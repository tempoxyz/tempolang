#!/bin/bash
cd ~/fixev
[ "$(git rev-parse HEAD)" = "$(cat ~/gf_head)" ] || { echo HEAD_MOVED > ~/gf_done; exit 1; }
sh scripts/bootstrap.sh --update > ~/gf_bootup.out 2>&1
( sh scripts/meter.sh --check > ~/gf_meter.out 2>&1; echo rc=$? >> ~/gf_meter.out ) &
( sh scripts/scorecard.sh --check > ~/gf_score.out 2>&1; echo rc=$? >> ~/gf_score.out ) &
( sh scripts/lint-tree.sh > ~/gf_lint.out 2>&1; echo rc=$? >> ~/gf_lint.out
  sh tests/store/v3_r3p.sh > ~/gf_v3.out 2>&1; echo rc=$? >> ~/gf_v3.out
  env EVICT_ONLY=1 bash tests/node/state_disk3/run.sh 2 300 > ~/gf_sd3.out 2>&1; echo rc=$? >> ~/gf_sd3.out ) &
wait
echo ALL_DONE > ~/gf_done

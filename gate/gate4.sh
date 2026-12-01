#!/bin/bash
cd ~/repos/tempoxyz/tempolang
[ "$(git rev-parse HEAD)" = "$(cat ~/g3_head)" ] || { echo HEAD_MOVED > ~/g4_done; exit 1; }
( sh scripts/meter.sh --check > ~/g4_meter.out 2>&1; echo rc=$? >> ~/g4_meter.out ) &
( sh scripts/scorecard.sh --check > ~/g4_score.out 2>&1; echo rc=$? >> ~/g4_score.out ) &
wait
while pgrep -f tests/store/r3_dst.sh >/dev/null; do sleep 10; done
echo ALL_DONE > ~/g4_done

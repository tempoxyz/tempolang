#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
H=$(git rev-parse HEAD); echo $H > ~/repos/gate4.head
(sh scripts/meter.sh --check > ~/repos/meter4.log 2>&1; echo exit=$? >> ~/repos/meter4.log) &
(sh scripts/scorecard.sh --check > ~/repos/score4.log 2>&1; echo exit=$? >> ~/repos/score4.log) &
wait
if tail -n1 ~/repos/meter4.log | grep -q 'exit=0' && tail -n1 ~/repos/score4.log | grep -q 'exit=0' && [ "$(git rev-parse HEAD)" = "$H" ]; then
  if git push origin HEAD:main > ~/repos/push4.log 2>&1; then echo pushed=$H >> ~/repos/push4.log; git push -q -f origin HEAD:wip/x3-ring-cov >> ~/repos/push4.log 2>&1; else echo push_failed >> ~/repos/push4.log; fi
else echo gates_failed >> ~/repos/push4.log; fi
echo alldone > ~/repos/gate4.done

#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
H=$(git rev-parse HEAD); echo $H > ~/repos/gate8.head
STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > ~/repos/bld8.log 2>&1; echo d3=$? >> ~/repos/bld8.log
(sh scripts/meter.sh --check > ~/repos/meter8.log 2>&1; echo exit=$? >> ~/repos/meter8.log) &
(sh scripts/scorecard.sh --check > ~/repos/score8.log 2>&1; echo exit=$? >> ~/repos/score8.log) &
wait
if tail -n1 ~/repos/meter8.log | grep -q exit=0 && tail -n1 ~/repos/score8.log | grep -q exit=0 && grep -q d3=0 ~/repos/bld8.log; then
  git fetch -q
  if [ "$(git rev-parse origin/main)" = "$(git merge-base HEAD origin/main)" ]; then
    git push origin HEAD:main > ~/repos/push8.log 2>&1 && echo pushed >> ~/repos/push8.log || echo push_failed >> ~/repos/push8.log
  else echo main_moved >> ~/repos/push8.log; fi
else echo gates_failed >> ~/repos/push8.log; fi
git fetch -q; git branch -r --contains $H | grep -q 'origin/main' && echo on_main >> ~/repos/push8.log
echo alldone > ~/repos/gate8.done

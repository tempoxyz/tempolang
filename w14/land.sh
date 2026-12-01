#!/bin/bash
# up to 4 tries: gate the exact head (builds, meter, scorecard), push only if main has not moved
cd /home/hand/repos/tempoxyz/tempolang
for try in 1 2 3 4; do
  git fetch -q; git rebase -q origin/main || { git rebase --abort; echo "try $try: rebase conflict" >> ~/repos/land.log; break; }
  H=$(git rev-parse HEAD); echo "try $try: head $H" >> ~/repos/land.log
  ok=1
  for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} > /tmp/lb.log 2>&1 || ok=0; done
  (sh scripts/meter.sh --check > ~/repos/meterL.log 2>&1; echo exit=$? >> ~/repos/meterL.log) &
  (sh scripts/scorecard.sh --check > ~/repos/scoreL.log 2>&1; echo exit=$? >> ~/repos/scoreL.log) &
  wait
  tail -n1 ~/repos/meterL.log | grep -q exit=0 || ok=0
  tail -n1 ~/repos/scoreL.log | grep -q exit=0 || ok=0
  if [ $ok = 0 ]; then echo "try $try: gates failed ($(grep -a 'meter: FAIL' ~/repos/meterL.log | head -1))" >> ~/repos/land.log; break; fi
  git fetch -q
  if [ "$(git rev-parse origin/main)" = "$(git merge-base HEAD origin/main)" ]; then
    if git push origin HEAD:main >> ~/repos/land.log 2>&1; then git fetch -q; git branch -r --contains $H | grep -q origin/main && echo "landed $H" >> ~/repos/land.log; break; fi
  fi
  echo "try $try: main moved" >> ~/repos/land.log
done
echo alldone >> ~/repos/land.log

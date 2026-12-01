#!/bin/bash
# meter inputs changed (state.sh, implicit_state ratchet): rerun meter and scorecard on the rebased head, then push (the pre-push hook waits out train 2's hold)
cd /home/hand/repos/tempoxyz/tempolang
L=~/repos/land4.log
git fetch -q; git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
H=$(git rev-parse HEAD); B0=$(git rev-parse origin/main); echo "head $H on $B0" >> $L
STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > /tmp/lb4.log 2>&1 || { echo "build failed" >> $L; echo alldone >> $L; exit 1; }
(sh scripts/meter.sh --check > ~/repos/meter4b.log 2>&1; echo exit=$? >> ~/repos/meter4b.log) &
(sh scripts/scorecard.sh --check > ~/repos/score4b.log 2>&1; echo exit=$? >> ~/repos/score4b.log) &
wait
tail -n1 ~/repos/meter4b.log | grep -q exit=0 && tail -n1 ~/repos/score4b.log | grep -q exit=0 || { echo "gates failed: $(grep -a 'meter: FAIL' ~/repos/meter4b.log | head -2)" >> $L; echo alldone >> $L; exit 1; }
echo "gates ok on $H" >> $L
git push origin HEAD:main >> $L 2>&1 && { git fetch -q; git branch -r --contains $H | grep -q origin/main && echo "landed $H" >> $L; } || echo "push refused (main moved)" >> $L
echo alldone >> $L

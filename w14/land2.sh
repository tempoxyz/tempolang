#!/bin/bash
# full gates once on the rebased head; then push under the push rule (main's later commits touching none of my files or meter inputs)
cd /home/hand/repos/tempoxyz/tempolang
git fetch -q; git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> ~/repos/land2.log; exit 1; }
H=$(git rev-parse HEAD); echo "head $H" >> ~/repos/land2.log
ok=1
for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=xe:/tmp/v_xe" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} > /tmp/lb.log 2>&1 || { ok=0; echo "build ${t##*:} failed" >> ~/repos/land2.log; }; done
sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb2.log 2>&1 || { ok=0; echo "s3 failed" >> ~/repos/land2.log; }
(sh scripts/meter.sh --check > ~/repos/meterM.log 2>&1; echo exit=$? >> ~/repos/meterM.log) &
(sh scripts/scorecard.sh --check > ~/repos/scoreM.log 2>&1; echo exit=$? >> ~/repos/scoreM.log) &
(PART=b bash tests/node/state_disk3/run.sh > ~/repos/sdM.log 2>&1; echo exit=$? >> ~/repos/sdM.log) &
wait
for f in meterM scoreM sdM; do tail -n1 ~/repos/$f.log | grep -q exit=0 || { ok=0; echo "$f failed" >> ~/repos/land2.log; }; done
[ $ok = 1 ] || { echo alldone >> ~/repos/land2.log; exit 1; }
for try in 1 2 3; do
  git fetch -q; base=$(git merge-base HEAD origin/main)
  if [ "$base" != "$(git rev-parse origin/main)" ]; then
    git diff --name-only $base..HEAD | sort > /tmp/m.txt; git diff --name-only $base..origin/main | sort > /tmp/t.txt
    ov=$(comm -12 /tmp/m.txt /tmp/t.txt); mi=$(grep -E '^scripts/meter|^scripts/scorecard.sh|^docs/scorecard.txt' /tmp/t.txt)
    rt=$(git diff $base..origin/main -- docs/ARCHITECTURE.md | grep -E '^[+-][A-Z][A-Za-z -]* ratchet: ')
    if [ -n "$ov$mi$rt" ]; then echo "main moved over my files or meter inputs: $ov $mi" >> ~/repos/land2.log; echo alldone >> ~/repos/land2.log; exit 1; fi
    git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> ~/repos/land2.log; exit 1; }
  fi
  if git push origin HEAD:main >> ~/repos/land2.log 2>&1; then
    P=$(git rev-parse HEAD); git fetch -q; git branch -r --contains $P | grep -q origin/main && echo "landed $P" >> ~/repos/land2.log
    (sh scripts/meter.sh --check > ~/repos/meterP.log 2>&1; echo exit=$? >> ~/repos/meterP.log)
    echo "post-push meter: $(tail -n1 ~/repos/meterP.log)" >> ~/repos/land2.log
    break
  fi
done
echo alldone >> ~/repos/land2.log

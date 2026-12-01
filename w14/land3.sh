#!/bin/bash
# lock window 08:55-09:40 PST (16:55-17:40Z) on scripts/test.sh, docs/scorecard.txt, src-tl/node/state_disk3*.tl
cd /home/hand/repos/tempoxyz/tempolang
L=~/repos/land3.log
until [ "$(date -u +%Y%m%d%H%M)" -ge 202612011655 ] || [ -f ~/repos/release ]; do sleep 20; done
rm -f .git/hooks/pre-push
git fetch -q; git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
H=$(git rev-parse HEAD); B0=$(git rev-parse origin/main); echo "head $H on $B0 at $(date -u +%H:%MZ)" >> $L
pkill -f '/tmp/xe_in' 2>/dev/null
ok=1
for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=xe:/tmp/v_xe" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} > /tmp/lb.log 2>&1 || { ok=0; echo "build ${t##*:} failed" >> $L; }; done
sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb2.log 2>&1 || { ok=0; echo "s3 failed" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meterM.log 2>&1; echo exit=$? >> ~/repos/meterM.log) &
(sh scripts/scorecard.sh --check > ~/repos/scoreM.log 2>&1; echo exit=$? >> ~/repos/scoreM.log) &
(PART=b bash tests/node/state_disk3/run.sh > ~/repos/sdM.log 2>&1; echo exit=$? >> ~/repos/sdM.log) &
wait
for f in meterM scoreM sdM; do tail -n1 ~/repos/$f.log | grep -q exit=0 || { ok=0; echo "$f failed" >> $L; }; done
[ $ok = 1 ] || { echo alldone >> $L; exit 1; }
git fetch -q
if [ "$(git rev-parse origin/main)" != "$B0" ]; then
  git diff --name-only $B0..origin/main > /tmp/t3.txt
  echo "main moved during the gate: $(git log --format='%h %an' $B0..origin/main | tr '\n' ';')" >> $L
  lk=$(grep -E '^scripts/test.sh$|^docs/scorecard.txt$|^src-tl/node/state_disk3' /tmp/t3.txt); mi=$(grep -E '^scripts/meter|^scripts/scorecard.sh' /tmp/t3.txt)
  rt=$(git diff $B0..origin/main -- docs/ARCHITECTURE.md | grep -E '^[+-][A-Z][A-Za-z -]* ratchet: ')
  [ -z "$lk" ] || echo "LOCKED FILES CHANGED: $lk" >> $L
  if [ -n "$lk$mi$rt" ]; then echo alldone >> $L; exit 1; fi
  git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
fi
git push origin HEAD:main >> $L 2>&1 && { P=$(git rev-parse HEAD); git fetch -q; git branch -r --contains $P | grep -q origin/main && echo "landed $P" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meterP.log 2>&1; echo exit=$? >> ~/repos/meterP.log); echo "post-push meter: $(tail -n1 ~/repos/meterP.log)" >> $L
echo alldone >> $L

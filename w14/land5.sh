#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
L=~/repos/land5.log
H=$(git rev-parse HEAD); B0=$(git rev-parse origin/main); echo "head $H on $B0 at $(date -u +%H:%MZ)" >> $L
sh scripts/bootstrap.sh > ~/repos/boot5.log 2>&1; echo "bootstrap exit=$?" >> $L
git status --short seed/ >> $L
pkill -f '/tmp/xe_in' 2>/dev/null
ok=1
for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=xe:/tmp/v_xe" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} > /tmp/lb5.log 2>&1 || { ok=0; echo "build ${t##*:} failed" >> $L; }; done
sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb5b.log 2>&1 || { ok=0; echo "s3 failed" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meter5.log 2>&1; echo exit=$? >> ~/repos/meter5.log) &
(sh scripts/scorecard.sh --check > ~/repos/score5.log 2>&1; echo exit=$? >> ~/repos/score5.log) &
(PART=b bash tests/node/state_disk3/run.sh > ~/repos/sd5.log 2>&1; echo exit=$? >> ~/repos/sd5.log) &
wait
for f in meter5 score5 sd5; do tail -n1 ~/repos/$f.log | grep -q exit=0 || { ok=0; echo "$f failed: $(grep -a 'meter: FAIL' ~/repos/$f.log | head -1)" >> $L; }; done
[ $ok = 1 ] || { echo alldone >> $L; exit 1; }
echo "gates ok on $H" >> $L
git fetch -q
if [ "$(git rev-parse origin/main)" != "$B0" ]; then
  git diff --name-only $B0..origin/main > /tmp/t5.txt
  git diff --name-only $B0..HEAD > /tmp/m5.txt
  ov=$(sort /tmp/t5.txt | comm -12 - <(sort /tmp/m5.txt)); mi=$(grep -E '^scripts/meter|^scripts/scorecard.sh|^docs/scorecard.txt|^seed/' /tmp/t5.txt)
  rt=$(git diff $B0..origin/main -- docs/ARCHITECTURE.md | grep -E '^[+-][A-Z][A-Za-z -]* ratchet: ')
  echo "main moved: $(git log --format=%h $B0..origin/main | tr '\n' ' ') overlap=[$ov] meter=[$mi] ratchet=[$(echo $rt | cut -c1-60)]" >> $L
  if [ -n "$ov$mi$rt" ]; then echo alldone >> $L; exit 1; fi
  git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
fi
P=$(git rev-parse HEAD)
git push origin HEAD:main >> $L 2>&1 && { git fetch -q; git branch -r --contains $P | grep -q origin/main && echo "landed $P" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meter5p.log 2>&1; echo exit=$? >> ~/repos/meter5p.log); echo "post-push meter: $(tail -n1 ~/repos/meter5p.log)" >> $L
echo alldone >> $L

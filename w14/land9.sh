#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
L=~/repos/land9.log; : > $L
H=$(git rev-parse HEAD); B0=$(git rev-parse origin/main); echo "head $H on $B0 at $(date -u +%H:%MZ) (build, sd3 PART=b, meter)" >> $L
ok=1
env STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > /tmp/lb9.log 2>&1 || { ok=0; echo "build failed" >> $L; }
sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb9b.log 2>&1 || { ok=0; echo "s3 failed" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meter9.log 2>&1; echo exit=$? >> ~/repos/meter9.log) &
(PART=b bash tests/node/state_disk3/run.sh > ~/repos/sd9.log 2>&1; echo exit=$? >> ~/repos/sd9.log) &
wait
for f in meter9 sd9; do tail -n1 ~/repos/$f.log | grep -q exit=0 || { ok=0; echo "$f failed: $(grep -a 'FAIL' ~/repos/$f.log | head -3 | cut -c1-120 | tr '\n' ';')" >> $L; }; done
[ $ok = 1 ] || { echo alldone >> $L; exit 1; }
echo "gates ok on $H" >> $L
git fetch -q
if [ "$(git rev-parse origin/main)" != "$B0" ]; then
  git diff --name-only $B0..origin/main > /tmp/t9.txt; git diff --name-only $B0..HEAD > /tmp/m9.txt
  ov=$(sort /tmp/t9.txt | comm -12 - <(sort /tmp/m9.txt)); mi=$(grep -E '^scripts/meter|^docs/ARCHITECTURE.md|^seed/' /tmp/t9.txt)
  echo "main moved: $(git log --format=%h $B0..origin/main | tr '\n' ' ') overlap=[$ov] meter=[$mi]" >> $L
  if [ -n "$ov$mi" ]; then echo "needs regate" >> $L; echo alldone >> $L; exit 1; fi
  git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
  env STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > /tmp/lb9c.log 2>&1 || { echo "post-rebase build failed" >> $L; echo alldone >> $L; exit 1; }
fi
P=$(git rev-parse HEAD)
git push origin HEAD:main >> $L 2>&1 && { git fetch -q; git branch -r --contains $P | grep -q origin/main && echo "landed $P" >> $L; }
echo alldone >> $L

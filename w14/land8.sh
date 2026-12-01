#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
L=~/repos/land8.log; : > $L
git fetch -q; git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
git log -1 --format=%B > /tmp/msg8.txt
sed -i '/^meter: the one red row, claims_tcb_lines/d' /tmp/msg8.txt; git commit -q --amend -F /tmp/msg8.txt
H=$(git rev-parse HEAD); B0=$(git rev-parse origin/main); echo "head $H on $B0 at $(date -u +%H:%MZ)" >> $L
ok=1
sh scripts/bootstrap.sh > ~/repos/boot8.log 2>&1 || { ok=0; echo "bootstrap failed" >> $L; }
for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=xe:/tmp/v_xe" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} > /tmp/lb8.log 2>&1 || { ok=0; echo "build ${t##*:} failed" >> $L; }; done
sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb8b.log 2>&1 || { ok=0; echo "s3 failed" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meter8x.log 2>&1; echo exit=$? >> ~/repos/meter8x.log) &
(sh scripts/scorecard.sh --check > ~/repos/score8x.log 2>&1; echo exit=$? >> ~/repos/score8x.log) &
(PART=b bash tests/node/state_disk3/run.sh > ~/repos/sd8.log 2>&1; echo exit=$? >> ~/repos/sd8.log) &
wait
for f in meter8x score8x sd8; do tail -n1 ~/repos/$f.log | grep -q exit=0 || { ok=0; echo "$f failed: $(grep -a 'FAIL' ~/repos/$f.log | head -3 | cut -c1-120 | tr '\n' ';')" >> $L; }; done
[ $ok = 1 ] || { echo alldone >> $L; exit 1; }
echo "gates ok on $H" >> $L
git fetch -q
if [ "$(git rev-parse origin/main)" != "$B0" ]; then
  git diff --name-only $B0..origin/main > /tmp/t8.txt; git diff --name-only $B0..HEAD > /tmp/m8.txt
  ov=$(sort /tmp/t8.txt | comm -12 - <(sort /tmp/m8.txt)); mi=$(grep -E '^scripts/meter|^scripts/scorecard.sh|^docs/scorecard.txt|^docs/ARCHITECTURE.md|^seed/' /tmp/t8.txt)
  echo "main moved: $(git log --format=%h $B0..origin/main | tr '\n' ' ') overlap=[$ov] meter=[$mi]" >> $L
  if [ -n "$ov$mi" ]; then echo "needs regate" >> $L; echo alldone >> $L; exit 1; fi
  git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
  env STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > /tmp/lb8c.log 2>&1 && sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb8d.log 2>&1 || { echo "post-rebase build failed" >> $L; echo alldone >> $L; exit 1; }
fi
P=$(git rev-parse HEAD)
git push origin HEAD:main >> $L 2>&1 && { git fetch -q; git branch -r --contains $P | grep -q origin/main && echo "landed $P" >> $L; }
echo alldone >> $L

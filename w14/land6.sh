#!/bin/bash
# full gates on the head rebased onto W1b's v3_r3p fix; meter's claims_tcb_lines row is known-red (pre-existing on main)
cd /home/hand/repos/tempoxyz/tempolang
L=~/repos/land6.log
git fetch -q; git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
git log -1 --format=%B > /tmp/msg6.txt
grep -q 'claims_tcb_lines' /tmp/msg6.txt || { printf '\nmeter: the one red row, claims_tcb_lines, is pre-existing on main (#992/#994) and this commit does not touch claims; every other row passes on this head.\n' >> /tmp/msg6.txt; git commit -q --amend -F /tmp/msg6.txt; }
H=$(git rev-parse HEAD); B0=$(git rev-parse origin/main); echo "head $H on $B0 at $(date -u +%H:%MZ)" >> $L
pkill -f '/tmp/xe_in' 2>/dev/null
ok=1
sh scripts/bootstrap.sh > ~/repos/boot6.log 2>&1 || { ok=0; echo "bootstrap failed" >> $L; }
for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=xe:/tmp/v_xe" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} > /tmp/lb6.log 2>&1 || { ok=0; echo "build ${t##*:} failed" >> $L; }; done
sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb6b.log 2>&1 || { ok=0; echo "s3 failed" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meter6.log 2>&1; echo exit=$? >> ~/repos/meter6.log) &
(sh scripts/scorecard.sh --check > ~/repos/score6.log 2>&1; echo exit=$? >> ~/repos/score6.log) &
(PART=b bash tests/node/state_disk3/run.sh > ~/repos/sd6.log 2>&1; echo exit=$? >> ~/repos/sd6.log) &
wait
fails=$(grep -a '^meter: FAIL' ~/repos/meter6.log | grep -v 'claims_tcb_lines')
[ -z "$fails" ] || { ok=0; echo "meter failed: $fails" >> $L; }
for f in score6 sd6; do tail -n1 ~/repos/$f.log | grep -q exit=0 || { ok=0; echo "$f failed" >> $L; }; done
[ $ok = 1 ] || { echo alldone >> $L; exit 1; }
echo "gates ok on $H (meter: $(grep -a '^meter: FAIL' ~/repos/meter6.log | cut -c1-80 | tr '\n' ';'))" >> $L
git fetch -q
if [ "$(git rev-parse origin/main)" != "$B0" ]; then
  git diff --name-only $B0..origin/main > /tmp/t6.txt; git diff --name-only $B0..HEAD > /tmp/m6.txt
  ov=$(sort /tmp/t6.txt | comm -12 - <(sort /tmp/m6.txt)); mi=$(grep -E '^scripts/meter|^scripts/scorecard.sh|^docs/scorecard.txt|^seed/' /tmp/t6.txt)
  rt=$(git diff $B0..origin/main -- docs/ARCHITECTURE.md | grep -E '^[+-][A-Z][A-Za-z -]* ratchet: ')
  echo "main moved: $(git log --format=%h $B0..origin/main | tr '\n' ' ') overlap=[$ov] meter=[$mi]" >> $L
  if [ -n "$ov$mi$rt" ]; then echo alldone >> $L; exit 1; fi
  git rebase -q origin/main || { git rebase --abort; echo "rebase conflict" >> $L; echo alldone >> $L; exit 1; }
fi
P=$(git rev-parse HEAD)
git push origin HEAD:main >> $L 2>&1 && { git fetch -q; git branch -r --contains $P | grep -q origin/main && echo "landed $P" >> $L; }
echo alldone >> $L

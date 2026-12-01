#!/bin/bash
# gates only on the rebased genesis fix; no push while meter is red (Georgios's rule, Dec 1)
cd /home/hand/repos/tempoxyz/tempolang
L=~/repos/land7.log; : > $L
H=$(git rev-parse HEAD); B0=$(git rev-parse origin/main); echo "head $H on $B0 at $(date -u +%H:%MZ)" >> $L
ok=1
sh scripts/bootstrap.sh > ~/repos/boot7.log 2>&1 || { ok=0; echo "bootstrap failed" >> $L; }
for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=xe:/tmp/v_xe" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} > /tmp/lb7.log 2>&1 || { ok=0; echo "build ${t##*:} failed" >> $L; }; done
sh tests/node/state_disk/build.sh disk3 /tmp/s3 > /tmp/lb7b.log 2>&1 || { ok=0; echo "s3 failed" >> $L; }
(sh scripts/meter.sh --check > ~/repos/meter7x.log 2>&1; echo exit=$? >> ~/repos/meter7x.log) &
(sh scripts/scorecard.sh --check > ~/repos/score7.log 2>&1; echo exit=$? >> ~/repos/score7.log) &
(PART=b bash tests/node/state_disk3/run.sh > ~/repos/sd7.log 2>&1; echo exit=$? >> ~/repos/sd7.log) &
wait
echo "meter fails: $(grep -a '^meter: FAIL' ~/repos/meter7x.log | cut -c1-90 | tr '\n' ';')" >> $L
for f in score7 sd7; do tail -n1 ~/repos/$f.log | grep -q exit=0 || { ok=0; echo "$f failed" >> $L; }; done
echo "ok=$ok on $H" >> $L; echo alldone >> $L

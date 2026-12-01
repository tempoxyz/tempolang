#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
H=$(git rev-parse HEAD); echo $H > ~/repos/gate7.head
for t in "STATE_FILES=xe XE_COLD=disk3:/tmp/v_d3" "STATE_FILES=xe:/tmp/v_xe" "STATE_FILES=full:/tmp/v_full"; do env ${t%%:*} sh scripts/node-devnet/build-validator.sh seed/tlc ${t##*:} >> ~/repos/bld7.log 2>&1; echo "${t##*:}=$?" >> ~/repos/bld7.log; done
sh tests/node/state_disk/build.sh disk3 /tmp/s3 >> ~/repos/bld7.log 2>&1; echo s3=$? >> ~/repos/bld7.log
(sh scripts/meter.sh --check > ~/repos/meter7.log 2>&1; echo exit=$? >> ~/repos/meter7.log) &
(sh scripts/scorecard.sh --check > ~/repos/score7.log 2>&1; echo exit=$? >> ~/repos/score7.log) &
wait
sh scripts/bootstrap.sh > ~/repos/boot7.log 2>&1; echo exit=$? >> ~/repos/boot7.log
TL0C=seed/tlc bash tests/node/xe_x3/run.sh seed/tlc > ~/repos/x37.log 2>&1; echo exit=$? >> ~/repos/x37.log
PART=b bash tests/node/state_disk3/run.sh > ~/repos/sd7.log 2>&1; echo exit=$? >> ~/repos/sd7.log
echo alldone > ~/repos/gate7.done

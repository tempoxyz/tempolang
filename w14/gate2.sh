#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
git log --oneline -1 > ~/repos/gate2.head
STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > ~/repos/bld2.log 2>&1; echo d3=$? >> ~/repos/bld2.log
STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_xe >> ~/repos/bld2.log 2>&1; echo xe=$? >> ~/repos/bld2.log
sh tests/node/state_disk/build.sh disk3 /tmp/s3 >> ~/repos/bld2.log 2>&1; echo s3=$? >> ~/repos/bld2.log
sh scripts/meter.sh --check > ~/repos/meter2.log 2>&1; echo exit=$? >> ~/repos/meter2.log
sh scripts/scorecard.sh --check > ~/repos/score2.log 2>&1; echo exit=$? >> ~/repos/score2.log
sh scripts/bootstrap.sh > ~/repos/boot2.log 2>&1; echo exit=$? >> ~/repos/boot2.log
echo alldone > ~/repos/gate2.done

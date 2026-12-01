#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
git log --oneline -1 > ~/repos/gate.head
sh scripts/meter.d/state.sh 2>/dev/null | grep '^meter implicit_state' > ~/repos/state.log
STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > ~/repos/bld.log 2>&1; echo d3=$? >> ~/repos/bld.log
STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_xe >> ~/repos/bld.log 2>&1; echo xe=$? >> ~/repos/bld.log
sh tests/node/state_disk/build.sh disk3 /tmp/s3 >> ~/repos/bld.log 2>&1; echo s3=$? >> ~/repos/bld.log
sh scripts/meter.sh --check > ~/repos/meter.log 2>&1; echo exit=$? >> ~/repos/meter.log
sh scripts/scorecard.sh --check > ~/repos/score.log 2>&1; echo exit=$? >> ~/repos/score.log
sh scripts/bootstrap.sh > ~/repos/boot.log 2>&1; echo exit=$? >> ~/repos/boot.log
TL0C=seed/tlc bash tests/node/xe_x3/run.sh seed/tlc > ~/repos/x3.log 2>&1; echo exit=$? >> ~/repos/x3.log
PART=b bash tests/node/state_disk3/run.sh > ~/repos/t_sd3e.log 2>&1; echo exit=$? >> ~/repos/t_sd3e.log
echo alldone > ~/repos/gate.done

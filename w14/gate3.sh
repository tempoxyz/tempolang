#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
git log --oneline -1 > ~/repos/gate3.head
sh scripts/meter.sh --check > ~/repos/meter3.log 2>&1; echo exit=$? >> ~/repos/meter3.log
sh scripts/scorecard.sh --check > ~/repos/score3.log 2>&1; echo exit=$? >> ~/repos/score3.log
STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > ~/repos/bld3.log 2>&1; echo d3=$? >> ~/repos/bld3.log
echo alldone > ~/repos/gate3.done

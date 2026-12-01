#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > ~/repos/bld5.log 2>&1; echo d3=$? >> ~/repos/bld5.log
STATE_FILES=xe sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_xe >> ~/repos/bld5.log 2>&1; echo xe=$? >> ~/repos/bld5.log
STATE_FILES=full sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_full >> ~/repos/bld5.log 2>&1; echo full=$? >> ~/repos/bld5.log
sh tests/node/state_disk/build.sh disk3 /tmp/s3 >> ~/repos/bld5.log 2>&1; echo s3=$? >> ~/repos/bld5.log
rm -rf ~/repos/t_pd; KEEP=1 W=$HOME/repos/t_pd VAL_STATE=xe_d3 VAL_ENV='TL_XE=3 TL_XE_SRC=0 TL_V3_PF=4 TL_D3H_CHECK=1 TL_D3H_WAIT=1 TL_X3_COV=1 TL_X3_STRICT=1' STEPS='1 2' bash tests/node/pipe_devnet/run.sh > ~/repos/pd5.log 2>&1; echo exit=$? >> ~/repos/pd5.log
PART=b bash tests/node/state_disk3/run.sh > ~/repos/t_sd5.log 2>&1; echo exit=$? >> ~/repos/t_sd5.log
echo alldone > ~/repos/gate5.done

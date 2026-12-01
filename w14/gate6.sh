#!/bin/bash
cd /home/hand/repos/tempoxyz/tempolang
STATE_FILES=xe XE_COLD=disk3 sh scripts/node-devnet/build-validator.sh seed/tlc /tmp/v_d3 > ~/repos/bld6.log 2>&1; echo d3=$? >> ~/repos/bld6.log
rm -rf ~/repos/t_pd6; KEEP=1 W=$HOME/repos/t_pd6 VAL_STATE=xe_d3 VAL_ENV='TL_XE=3 TL_XE_SRC=0 TL_V3_PF=4 TL_D3H_CHECK=1 TL_V3_RT_MIB=32 TL_D3H_WAIT=1 TL_X3_COV=1 TL_X3_STRICT=1 TL_X3R_WAIT=1' STEPS='1 2 4' bash tests/node/pipe_devnet/run.sh > ~/repos/pd6.log 2>&1; echo exit=$? >> ~/repos/pd6.log
echo alldone > ~/repos/gate6.done

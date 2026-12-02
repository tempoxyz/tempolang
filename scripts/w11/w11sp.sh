#!/bin/bash
cd ~/repos/tempoxyz/tempolang
rm -rf /tmp/xd3s; KEEP=1 W=/tmp/xd3s VAL_STATE=xe_d3 VAL_ENV="TL_XE=3 TL_XE_SRC=0 TL_V3_PF=4 TL_D3H_CHECK=1 TL_V3_RT_MIB=32 TL_D3H_WAIT=1 TL_X3_HKR=1 TL_D3H_SPRE=1" STEPS="1 2 4" bash tests/node/pipe_devnet/run.sh > /tmp/xd3s.log 2>&1; echo "rc=$?"
grep -c '^ok ' /tmp/xd3s.log; grep -E '^FAIL' /tmp/xd3s.log | head -5
grep -h 'answers ring/seen/absent' /tmp/xd3s/kill.out 2>/dev/null | tail -1 | cut -c1-200
grep -rhoE 'x3_hk=[0-9]+ x3_hkt=[0-9]+ x3_sp=[0-9]+ x3_spl=[0-9]+' /tmp/xd3s 2>/dev/null | tail -3
grep -rh 'hinted' /tmp/xd3s 2>/dev/null | head -2
echo SPDONE

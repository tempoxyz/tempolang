#!/bin/sh
while ! grep -q R2DONE ~/w3/pwe-fix/r2.sum 2>/dev/null; do sleep 20; done
B="TL_PIPE=1 TL_D3_R3=1"
sh ~/w3/pwe-fix/rr.sh ~/w3/pwe-fix/r3.sum "v_diag:pweL:$B TL_D3_PW=1 TL_D3_PWE=1" "v_diag:pipeL:$B" "v_diag:pwseleL:$B TL_D3_PW=1 TL_D3_PWE=1 TL_D3_PWSEL=1"

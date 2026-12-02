#!/bin/sh
# round 1 (the cause): build the diag commit, then pipe / pwe / pwsele on it, all under the heavy lock
exec flock ~/w3/heavy.lock sh -c '
cd ~/w3/pwe-fix
S=r1.sum
B="TL_PIPE=1 TL_D3_R3=1"
sh b.sh fe353bca9 bin/v_diag > b_diag.out 2>&1; echo "build rc=$? $(date -u +%T)" >> $S
[ -x bin/v_diag ] || exit 1
df -h ~ | tail -1 >> $S
sh pd.sh v_diag pwe "$B TL_D3_PW=1 TL_D3_PWE=1"; echo "pwe $(tail -1 pd/v_diag-pwe.log) $(date -u +%T)" >> $S
sh pd.sh v_diag pipe "$B"; echo "pipe $(tail -1 pd/v_diag-pipe.log) $(date -u +%T)" >> $S
sh pd.sh v_diag pwsele "$B TL_D3_PW=1 TL_D3_PWE=1 TL_D3_PWSEL=1"; echo "pwsele $(tail -1 pd/v_diag-pwsele.log) $(date -u +%T)" >> $S
echo R1DONE >> $S
'

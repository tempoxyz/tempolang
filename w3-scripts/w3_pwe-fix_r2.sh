#!/bin/sh
# round 2 (the fix): build REV, then pipe / pwe / pwe+pin / pwsele / pwsele+pin, under the heavy lock
REV=${1:-26b1f06c4}; T=${2:-v_fix}
exec flock ~/w3/heavy.lock sh -c '
cd ~/w3/pwe-fix
S=r2.sum; REV='$REV'; T='$T'
B="TL_PIPE=1 TL_D3_R3=1"
sh b.sh $REV bin/$T > b_$T.out 2>&1; echo "build $REV rc=$? $(date -u +%T)" >> $S
[ -x bin/$T ] || exit 1
df -h ~ | tail -1 >> $S
for a in "pwe|$B TL_D3_PW=1 TL_D3_PWE=1" "pipe|$B" "pwepin|$B TL_D3_PW=1 TL_D3_PWE=1 TL_D3_PWPIN=1" "pwsele|$B TL_D3_PW=1 TL_D3_PWE=1 TL_D3_PWSEL=1" "pwselepin|$B TL_D3_PW=1 TL_D3_PWE=1 TL_D3_PWSEL=1 TL_D3_PWPIN=1"; do
  n=${a%%|*}; e=${a#*|}
  sh pd.sh $T $n "$e"; echo "$n $(tail -1 pd/$T-$n.log) $(date -u +%T)" >> $S
done
echo R2DONE >> $S
'

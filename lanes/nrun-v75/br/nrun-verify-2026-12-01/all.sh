#!/bin/sh
# ORDER="0 1 1 0 0 1" BUNDLE=... PFX=x START=0
n=${START:-0}
for arm in $ORDER; do
  n=$((n + 1)); tag=${PFX:-r}$n-n$arm
  echo "$(date -u +%T) run $tag" >> /home/ubuntu/all.log
  sh /home/ubuntu/tools/drive.sh $tag $arm $BUNDLE >> /home/ubuntu/all.log 2>&1
  echo "$(date -u +%T) done $tag" >> /home/ubuntu/all.log
  [ -f /home/ubuntu/STOP ] && break
done
echo ALLDONE >> /home/ubuntu/all.log

#!/bin/sh
[ -n "$ORDER" ] || ORDER="A B B A A B"
n=0
for arm in $ORDER; do
  n=$((n + 1)); tag=r$n$arm
  echo "$(date -u +%T) run $tag" >> /home/ubuntu/all.log
  sh /home/ubuntu/tools/drive.sh $tag $arm >> /home/ubuntu/all.log 2>&1
  echo "$(date -u +%T) done $tag" >> /home/ubuntu/all.log
  [ -f /home/ubuntu/STOP ] && break
done
echo ALLDONE >> /home/ubuntu/all.log

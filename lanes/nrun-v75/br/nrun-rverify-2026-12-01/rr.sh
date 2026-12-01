#!/bin/bash
. /home/ubuntu/env.sh
cd /home/ubuntu/tempolang
L=/home/ubuntu/rr.log
until grep -q RRBASE /home/ubuntu/chain.log && grep -q "done $1" /home/ubuntu/all.log; do sleep 10; done
tag=$1; cpus=$2
log=$(cat $SD/results/$tag.logname)
read -r n h < <(awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) { n = substr($i, 3) + 0; if (n >= m) { m = n; d = $3 } } } END { print m + 0, d }' "$log")
echo "$(date -u +%T) $tag rverify n=$n h=$h cpus=$cpus" >> $L
taskset -c $cpus bash scripts/engine/xe_box.sh rverify $tag $n $h > /home/ubuntu/rr-$tag.out 2>&1
echo "$(date -u +%T) $tag rc=$?" >> $L

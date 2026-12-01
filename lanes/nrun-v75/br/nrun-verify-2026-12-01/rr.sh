#!/bin/bash
# rr.sh: after the Rust base exists and the short loads are done, Rust's block-by-block replay of v3-n1, v4-n0 (short chains), v1-n1, v2-n0 in parallel, 12 CPUs each
. /home/ubuntu/env.sh
cd /home/ubuntu/tempolang
L=/home/ubuntu/rr.log
until grep -q RRBASE /home/ubuntu/chain.log && grep -q "done v4-n0" /home/ubuntu/all.log; do sleep 10; done
echo "$(date -u +%T) base: $(grep RRBASE /home/ubuntu/chain.log)" >> $L
set -- v3-n1:0-11 v4-n0:12-23 v1-n1:24-35 v2-n0:36-47
for a; do
  tag=${a%%:*}; cpus=${a#*:}
  log=$(cat $SD/results/$tag.logname)
  read -r n h < <(awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) { n = substr($i, 3) + 0; if (n >= m) { m = n; d = $3 } } } END { print m + 0, d }' "$log")
  echo "$(date -u +%T) $tag rverify n=$n h=$h cpus=$cpus" >> $L
  ( taskset -c $cpus bash scripts/engine/xe_box.sh rverify $tag $n $h > /home/ubuntu/rr-$tag.out 2>&1; echo "$(date -u +%T) $tag rc=$?" >> $L ) &
  sleep 20
done
wait
echo "$(date -u +%T) RRDONE" >> $L

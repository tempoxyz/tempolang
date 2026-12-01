#!/bin/sh
# seq.sh: run "TAG BUNDLE [ENV=..]" lines from /home/ubuntu/queue.txt in order
while read -r tag bundle envs; do
  [ -z "$tag" ] && continue
  echo "$(date -u +%T) run $tag" >> /home/ubuntu/seq.log
  env $envs sh /home/ubuntu/imp.sh $tag $bundle
  echo "$(date -u +%T) done $tag: $(grep '^end' /home/ubuntu/res/$tag/times)" >> /home/ubuntu/seq.log
done < /home/ubuntu/queue.txt
echo SEQDONE >> /home/ubuntu/seq.log

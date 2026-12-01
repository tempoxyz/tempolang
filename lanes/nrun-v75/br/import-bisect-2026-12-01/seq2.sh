#!/bin/sh
# seq2.sh: wait for any running imp.sh, then run queue2.txt lines through imp2.sh; queue2.txt is re-read after each run (consumed lines in queue2.done)
while pgrep -f 'imp.sh g0' > /dev/null; do sleep 5; done
cp /data/storage/dd/tempolang@disk3-bloat10gf/import.json /home/ubuntu/res/g0-90a9/ 2>/dev/null
echo "$(date -u +%T) done g0-90a9: $(grep '^end' /home/ubuntu/res/g0-90a9/times)" >> /home/ubuntu/seq.log
touch /home/ubuntu/queue2.done
while :; do
  line=$(grep -v -x -F -f /home/ubuntu/queue2.done /home/ubuntu/queue2.txt 2>/dev/null | head -1)
  [ -z "$line" ] && { [ -f /home/ubuntu/QUIT ] && break; sleep 5; continue; }
  echo "$line" >> /home/ubuntu/queue2.done
  set -- $line; tag=$1; bundle=$2; shift 2
  echo "$(date -u +%T) run $tag" >> /home/ubuntu/seq.log
  env "$@" sh /home/ubuntu/imp2.sh $tag $bundle
  echo "$(date -u +%T) done $tag: $(grep '^end' /home/ubuntu/res/$tag/times)" >> /home/ubuntu/seq.log
done

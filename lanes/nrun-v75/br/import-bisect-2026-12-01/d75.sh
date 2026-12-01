#!/bin/sh
# d75.sh: after the queued 10 GiB runs, generate bloat75gf, then queue the two endpoints at 75 GiB
cd /home/ubuntu/tl
until grep -q 'done b1-3380-nrun0' /home/ubuntu/seq.log; do sleep 5; done
export SD=/data/storage SIZE_MIB=76800 BLOAT_BALANCE=16777215
t0=$(date +%s); echo "$(date -u +%T) data bloat75gf start" >> /home/ubuntu/seq.log
sh scripts/storage/setup.sh bloat75gf > /home/ubuntu/data75.log 2>&1
echo "$(date -u +%T) data bloat75gf done $(( $(date +%s) - t0 ))s rc=$?" >> /home/ubuntu/seq.log
cat $SD/bloat75gf/counts >> /home/ubuntu/seq.log
printf '%s\n' "g75-90a9 /home/ubuntu/bin/tl-disk3-90a9cfd18 DS=bloat75gf PERF_AT=120" "b75-3380 /home/ubuntu/bin/tl-disk3-3380be74c DS=bloat75gf PERF_AT=120" >> /home/ubuntu/queue2.txt

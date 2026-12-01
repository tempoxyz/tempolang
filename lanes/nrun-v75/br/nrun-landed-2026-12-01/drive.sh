#!/bin/sh
# drive.sh TAG ARM BUNDLE: one stage100 load (cold+warm, 150k) with iosamp; ARM = TL_V2_NRUN,
# BUNDLE = path of the tempolang bundle (TL_FRONT_DISK3). DS from env.sh (bloat75gf) unless DS is set;
# WORKLOAD=disk (disk_budget.md section 3): LOAD_ACCOUNTS left to load.sh's default (SIGNABLE / (2 x pipes)).
# LOAD_MEMSTAT keeps the node cgroup's memory.stat samples for xe_box.sh rescore (de911927).
ds0=${DS:-}; wl=${WORKLOAD:-}
. /home/ubuntu/env.sh
[ -n "$ds0" ] && export DS=$ds0
tag=$1; arm=$2; bundle=$3
cd /home/ubuntu/tempolang
export TL_FRONT_DISK3=$bundle
export CPUS=0-7 MEM_CAP=24G COLD=1 DURATION=90 TPS=150000 TXGEN_PIPES=4 TXGEN_CPUS=8-23 PROFILE=0 TL_D3X_LOG=1 READY_TIMEOUT=3600
if [ "$wl" = disk ]; then export WORKLOAD=disk LOAD_DROP=1; unset LOAD_ACCOUNTS; else export LOAD_ACCOUNTS=1250; fi
unset TL_D3_MERGE_K; export TL_V2_NRUN=$arm
export LOAD_MEMSTAT=$SD/results/$tag.memstat
R=/home/ubuntu/res/$tag; mkdir -p $R
env | grep -E '^(TL_|CPUS|MEM_CAP|COLD|DURATION|TPS|TXGEN|LOAD_|WORKLOAD|DS=|SIGNABLE|DISK_CEIL)' | sort > $R/env.txt
python3 /home/ubuntu/tools/iosamp.py $R/io 0.1 & ip=$!
( until p=$(pgrep -o -f sx_validator_full); do sleep 1; done; sleep 5; tr '\0' '\n' < /proc/$p/environ | grep -E '^TL_' | sort > $R/node-env.txt ) &
( sleep 60; grep MHz /proc/cpuinfo | head -8 > $R/mhz.txt; cat /sys/devices/system/cpu/cpu[0-7]/cpufreq/scaling_cur_freq >> $R/mhz.txt ) &
t0=$(date +%s); echo "start $(date -u +%FT%TZ)" > $R/times
sh scripts/engine/loadprof/run.sh $tag $DS 150000 0 "--max-pending 0" > $R/run.out 2>&1
echo "end $(date -u +%FT%TZ) $(( $(date +%s) - t0 ))s" >> $R/times
kill $ip; wait $ip
log=$(ls -t /data/storage/logs/load-tempolang-$DS-*.log | head -1); cp "$log" $R/node.log; echo "$log" > $R/node.log.path
[ -d "$log.d" ] && cp -r "$log.d" $R/node.log.d
grep -E '^(X merge|X mstat|state_disk3 stx)' $R/node.log > $R/x-merge.txt
cp -r /data/storage/results/$tag.[!s]* $R/ 2>/dev/null
bash scripts/engine/xe_box.sh rescore $tag > $R/rescore.txt 2>&1
bash scripts/engine/xe_box.sh show $tag > $R/show.txt 2>&1
chmod -R a+r $R
echo DONE

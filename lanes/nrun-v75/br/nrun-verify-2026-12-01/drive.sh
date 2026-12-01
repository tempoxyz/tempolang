#!/bin/sh
# drive.sh TAG ARM BUNDLE [STORE]: one stage100 load (cold+warm, 150k, bloat75gf) with iosamp; ARM = TL_V2_NRUN,
# BUNDLE = path of the tempolang bundle (TL_FRONT_DISK3), STORE=1 keeps the block store and chain for Rust's replay
. /home/ubuntu/env.sh
tag=$1; arm=$2; bundle=$3; store=${4:-0}
cd /home/ubuntu/tempolang
export TL_FRONT_DISK3=$bundle
export CPUS=0-7 MEM_CAP=24G COLD=1 DURATION=90 TPS=150000 TXGEN_PIPES=4 TXGEN_CPUS=8-23 LOAD_ACCOUNTS=1250 PROFILE=0 TL_D3X_LOG=1 READY_TIMEOUT=3600
unset TL_D3_MERGE_K; export TL_V2_NRUN=$arm
if [ "$store" = 1 ]; then export LOAD_STORE=$SD/results/$tag.store LOAD_CHAIN=$SD/results/$tag.chain XE_CHAIN_RAW=0 LOAD_LOGFILE=$SD/results/$tag.logname; fi
R=/home/ubuntu/res/$tag; mkdir -p $R
env | grep -E '^(TL_|CPUS|MEM_CAP|COLD|DURATION|TPS|TXGEN|LOAD_)' | sort > $R/env.txt
python3 /home/ubuntu/tools/iosamp.py $R/io 0.1 & ip=$!
( until p=$(pgrep -o -f sx_validator_full); do sleep 1; done; sleep 5; tr '\0' '\n' < /proc/$p/environ | grep -E '^TL_' | sort > $R/node-env.txt ) &
( sleep 60; grep MHz /proc/cpuinfo | head -8 > $R/mhz.txt; cat /sys/devices/system/cpu/cpu[0-7]/cpufreq/scaling_cur_freq >> $R/mhz.txt ) &
t0=$(date +%s); echo "start $(date -u +%FT%TZ)" > $R/times
sh scripts/engine/loadprof/run.sh $tag bloat75gf 150000 0 "--max-pending 0" > $R/run.out 2>&1
echo "end $(date -u +%FT%TZ) $(( $(date +%s) - t0 ))s" >> $R/times
kill $ip; wait $ip
log=$(ls -t /data/storage/logs/load-tempolang-bloat75gf-*.log | head -1); cp "$log" $R/node.log; echo "$log" > $R/node.log.path
[ "$store" = 1 ] && [ ! -s $SD/results/$tag.logname ] && echo "$log" > $SD/results/$tag.logname
grep -E '^(X merge|X mstat|state_disk3 stx)' $R/node.log > $R/x-merge.txt
cp -r /data/storage/results/$tag.[!s]* $R/ 2>/dev/null
chmod -R a+r $R
echo DONE

#!/bin/sh
# imp.sh TAG BUNDLE: one disk3 import of $DS (default bloat10gf) into a fresh datadir, du sampled every 10 s.
# MAXS: stop after this many seconds (default 2400). PERF_AT: perf record CPUs 0-7 for 30 s at that second (0 = no).
tag=$1; bundle=$2
export SD=/data/storage DS=${DS:-bloat10gf} PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/bin:$PATH"
export TL_FRONT_DISK3=$bundle GROUP=ib-$tag AXES=import CPUS=0-7 MEM_CAP=24G COLD=1
R=/home/ubuntu/res/$tag; mkdir -p $R; rm -rf $R/*
dd=$SD/dd/tempolang@disk3-$DS
cd /home/ubuntu/tl
sha256sum $bundle > $R/bundle.sha; head -3 $bundle | tail -1 >> $R/bundle.sha; $bundle --version >> $R/bundle.sha 2>&1
env | grep -E '^(TL_|CPUS|MEM_CAP|COLD|DS=|GROUP)' | sort > $R/env.txt
grep MHz /proc/cpuinfo | awk '{s+=$4;n++} END {print "mean MHz all cpus idle:", s/n}' > $R/mhz.txt
t0=$(date +%s); echo "start $(date -u +%FT%TZ)" > $R/times
sh scripts/storage/stage100.sh import tempolang@disk3 > $R/stage.out 2>&1 &
sp=$!
stopped=0; perfd=0
while kill -0 $sp 2>/dev/null; do
  sleep 10; e=$(( $(date +%s) - t0 ))
  echo "$e $(du -s -B1 $dd 2>/dev/null | cut -f1)" >> $R/du.txt
  if [ $e -ge 60 ] && [ ! -s $R/mhz60.txt ]; then cat /sys/devices/system/cpu/cpu[0-7]/cpufreq/scaling_cur_freq > $R/mhz60.txt; fi
  if [ "${PERF_AT:-0}" -gt 0 ] && [ $e -ge ${PERF_AT} ] && [ $perfd = 0 ]; then perfd=1
    ( sudo perf record -q -a -C 0-7 -F 999 -g -o $R/perf.data -- sleep 30 > /dev/null 2>&1; sudo chmod a+r $R/perf.data ) & fi
  if [ $e -ge ${MAXS:-2400} ]; then stopped=1; echo "stopping at $e s" >> $R/times; pkill -f init-from-binary-dump; sleep 3; pkill -9 -f init-from-binary-dump; break; fi
done
wait $sp 2>/dev/null; rc=$?
e=$(( $(date +%s) - t0 ))
sync
echo "end $(date -u +%FT%TZ) ${e}s rc=$rc stopped=$stopped datadir_bytes=$(du -s -B1 $dd | cut -f1)" >> $R/times
cp $SD/results/ib-$tag.import.tempolang@disk3.out $R/ 2>/dev/null
l=$(ls -t $SD/logs/import-tempolang-$DS-*.log 2>/dev/null | head -1); [ -n "$l" ] && cp "$l" $R/import.log
cp $dd/import.json $R/ 2>/dev/null; wait
echo DONE >> $R/times

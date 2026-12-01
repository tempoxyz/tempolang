#!/bin/bash
set -u
L=~/w11box.log
log(){ echo "== $(date -u +%H:%M:%S) $*" >> $L; }
sudo apt-get update -q >/dev/null 2>&1; sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q git jq xxd python3 binutils linux-tools-common linux-tools-$(uname -r) >/dev/null 2>&1
sudo modprobe msr; sudo sysctl -q kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
cd ~ && /usr/bin/git clone -q https://github.com/tempoxyz/tempolang.git && cd tempolang && /usr/bin/git checkout -q ${HEADSHA}
log "head $(/usr/bin/git rev-parse HEAD)"
export SD=/data/storage DS=bloat1gf
sudo -E bash scripts/engine/xe_box.sh setup >> $L 2>&1 || { log SETUP_FAIL; exit 1; }
log data10; sudo -E env DS=bloat10gf SIZE_MIB=10240 BLOAT_BALANCE=16777215 sh scripts/storage/stage100.sh data >> $L 2>&1 || { log DATA_FAIL; exit 1; }
sudo chown -R ubuntu: $SD
export DS=bloat10gf DURATION=30
B=$SD/b-w11
STATE_FILES=xe XE_COLD=disk3 bash scripts/engine/xe_box.sh pack $B >> $L 2>&1 || { log PACK_FAIL; exit 1; }
run(){ t=$1; shift; sudo bash scripts/engine/xe_box.sh gate >> $L 2>&1; log "run $t $*"; VERIFY=0 sudo -E bash scripts/engine/xe_box.sh d3run $t $B TL_XE_SRC=1 "$@" >> $L 2>&1; log "done $t rc=$?"; }
prof(){ for i in $(seq 1 900); do p=$(pgrep -o -f 'sx_validator_full'); [ -n "$p" ] && pgrep -f txgen >/dev/null && break; sleep 1; done; sleep 3; echo "Lpid $p" >> ~/perf.log
  sudo perf record --call-graph fp -e cycles:pp -c 400009 -t $p -o ~/cg.data -- sleep 12 >> ~/perf.log 2>&1
  sudo perf record --call-graph fp -e syscalls:sys_enter_pread64 -e syscalls:sys_enter_read -e syscalls:sys_enter_io_uring_enter -t $p -o ~/sc.data -- sleep 8 >> ~/perf.log 2>&1
  sudo perf record -e ibs_op// -c 200000 -d --weight -t $p -o ~/mem.data -- sleep 6 >> ~/perf.log 2>&1
  sudo cp /tmp/perf-$p.map ~/jit.map 2>/dev/null
  sudo chmod a+r ~/cg.data ~/sc.data ~/mem.data ~/jit.map 2>/dev/null; echo PROFDONE >> ~/perf.log; }
run p-0
prof & run p-1 TL_PERFMAP=1; wait
bash scripts/engine/xe_box.sh show p-0 p-1 >> $L 2>&1
for t in p-0 p-1; do cp $(cat $SD/results/$t.logname) ~/$t.nodelog; done
cp $B.syms ~/syms
log ALLDONE

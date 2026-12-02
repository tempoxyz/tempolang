#!/bin/bash
set -u
L=~/w11box.log
log(){ echo "== $(date -u +%H:%M:%S) $*" >> $L; }
sudo apt-get update -q >/dev/null 2>&1; sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q git jq xxd python3 binutils linux-tools-common linux-tools-$(uname -r) >/dev/null 2>&1
sudo modprobe msr
cd ~ && /usr/bin/git clone -q https://github.com/tempoxyz/tempolang.git && cd tempolang && /usr/bin/git fetch -q origin ${BR} && /usr/bin/git checkout -q -f FETCH_HEAD
log "head $(/usr/bin/git rev-parse HEAD)"
export SD=/data/storage DS=bloat1gf
sudo -E bash scripts/engine/xe_box.sh setup >> $L 2>&1 || { log SETUP_FAIL; exit 1; }
log data10; sudo -E env DS=bloat10gf SIZE_MIB=10240 BLOAT_BALANCE=16777215 sh scripts/storage/stage100.sh data >> $L 2>&1 || { log DATA_FAIL; exit 1; }
sudo chown -R ubuntu: $SD
export DS=bloat10gf DURATION=30
B=$SD/b-w11
STATE_FILES=xe XE_COLD=disk3 bash scripts/engine/xe_box.sh pack $B >> $L 2>&1 || { log PACK_FAIL; exit 1; }
run(){ t=$1; v=$2; sudo bash scripts/engine/xe_box.sh gate >> $L 2>&1; log "run $t ${SW}=$v"; VERIFY=0 sudo -E bash scripts/engine/xe_box.sh d3run $t $B TL_XE_SRC=1 ${EXTRA:-} ${SW}=$v >> $L 2>&1; log "done $t rc=$?"; }
run h-a1 0; run h-b1 1; run h-b2 1; run h-a2 0; run h-a3 0; run h-b3 1
bash scripts/engine/xe_box.sh show h-a1 h-a2 h-a3 h-b1 h-b2 h-b3 >> $L 2>&1
for t in h-a1 h-a2 h-a3 h-b1 h-b2 h-b3; do cp $(cat $SD/results/$t.logname) ~/$t.nodelog; done
log RUNSDONE
for t in ${VTAGS}; do log "verify $t"; sudo -E bash scripts/engine/xe_box.sh verify $t >> $L 2>&1; log "verified $t rc=$?"; done
bash scripts/engine/xe_box.sh show h-a1 h-a2 h-a3 h-b1 h-b2 h-b3 >> $L 2>&1
log ALLDONE

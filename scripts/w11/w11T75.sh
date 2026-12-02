#!/bin/bash
# W11 75 GiB A/B, box T (measure). Env: SHA (commit to build), BUNDLE (path to the packed tl-xe-d3 on T)
set -u
L=~/w11T.log; log(){ echo "== $(date -u +%H:%M:%S) $*" >> $L; }
sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git "linux-tools-$(uname -r)" linux-tools-common >/dev/null 2>&1
/usr/bin/git clone -q https://github.com/tempoxyz/tempolang ~/tl && cd ~/tl && /usr/bin/git checkout -q $SHA
log "head $(/usr/bin/git rev-parse HEAD)"
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance | sudo tee $g >/dev/null; done
sudo modprobe msr; sudo bash scripts/engine/xe_box.sh gate >> $L 2>&1 || { log GATE_FAIL; exit 1; }
cat > ~/w11T_root.sh <<'EOF'
export SD=/data/storage DS=bloat75gf SIZE_MIB=76800 BLOAT_BALANCE=16777215
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
iptables -t raw -C PREROUTING -i lo -j NOTRACK 2> /dev/null || iptables -t raw -I PREROUTING -i lo -j NOTRACK
iptables -t raw -C OUTPUT -o lo -j NOTRACK 2> /dev/null || iptables -t raw -I OUTPUT -o lo -j NOTRACK
ph=/home/ubuntu/placeholder; printf '#!/bin/sh\nexit 0\n' > $ph; chmod +x $ph
cd /home/ubuntu/tl
TL_FRONT_DISK3=$ph sh scripts/storage/stage100.sh prep || exit 11
sh scripts/storage/stage100.sh data || exit 12
sha256sum $SD/bloat75gf/*.bin 2>/dev/null | head -2
mkdir -p $SD/bundle && cp $BUNDLE $SD/bundle/tl-xe-d3 && chmod +x $SD/bundle/tl-xe-d3; chown -R ubuntu: $SD
TL_FRONT_DISK3=$SD/bundle/tl-xe-d3 GROUP=imp-d3 AXES=import sh scripts/storage/stage100.sh import tempolang@disk3 || exit 13
EOF
log setup; sudo -E BUNDLE=$BUNDLE /bin/bash ~/w11T_root.sh >> $L 2>&1 || { log "SETUP_FAIL rc=$?"; exit 1; }
log SETUP_DONE
export SD=/data/storage DS=bloat75gf
run(){ t=$1; v=$2; sudo bash scripts/engine/xe_box.sh gate >> $L 2>&1; log "run $t SPRE=$v"; sudo -E bash scripts/engine/xe_box.sh d3run $t $SD/bundle/tl-xe-d3 TL_XE_SRC=1 CPUS=0-7 MEM_CAP=24G COLD=1 DURATION=30 PHASES=cold TPS=150000 TXGEN_CPUS=8-23,32-47 TXGEN_PIPES=4 VERIFY=0 TL_X3_HKR=1 TL_D3H_SPRE=$v >> $L 2>&1; log "done $t rc=$?"; python3 -I scripts/engine/kv_sum.py $SD $t > $SD/results/$t.kvsum.json 2>/dev/null; }
run s-a1 0; run s-b1 1; run s-b2 1; run s-a2 0; run s-a3 0; run s-b3 1
bash scripts/engine/xe_box.sh show s-a1 s-a2 s-a3 s-b1 s-b2 s-b3 >> $L 2>&1
# stage chains for R
mkdir -p ~/stage; for t in s-a1 s-a2 s-a3 s-b1 s-b2 s-b3; do lg=$(cat $SD/results/$t.logname); mkdir -p ~/stage/$t; sudo cp -r $SD/results/$t.* ~/stage/$t/; sudo cp $lg ~/stage/$t/; [ -d $lg.d ] && sudo mkdir -p ~/stage/$t/logd && sudo cp $lg.d/blocks-*.jsonl $lg.d/*.win ~/stage/$t/logd/ 2>/dev/null; echo "$lg" > ~/stage/$t/LOGPATH; done
sudo cp $SD/bloat75gf/node-devnet/genesis.json ~/stage/; sudo chown -R ubuntu: ~/stage; (cd ~/stage && find . -type f -exec sha256sum {} + > SHA256SUMS)
log RUNSDONE

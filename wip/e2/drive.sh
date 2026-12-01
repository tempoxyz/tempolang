#!/bin/bash
# E2 on one m4-metal-large: fio ceilings, bloat100gfs, disk3 import, then
# WORKLOAD=disk all-cold (A: LOAD_DROP=1) vs DRAM allowed (B: LOAD_DROP=0),
# interleaved N=3, cold and warm phases, LOAD_BIOHIST=1, TL_D3_R3_PROV=3
set -u
cd ~/tl
log() { echo "e2 $(date -u +%H:%M:%S): $*"; }
sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null; sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq mdadm fio bpftrace sysstat >/dev/null 2>&1; sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq linux-tools-$(uname -r) >/dev/null 2>&1 || sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq linux-tools-generic >/dev/null 2>&1; log "perf: $(perf --version 2>&1 | head -1)"
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance | sudo tee $g >/dev/null; done
sudo mdadm --create /dev/md/data --run --level=0 --chunk=512 --raid-devices=2 /dev/nvme2n1 /dev/nvme3n1 >/dev/null 2>&1
sudo mkfs.ext4 -q -F -E lazy_itable_init=0,lazy_journal_init=0 /dev/md/data && sudo mkdir -p /data && sudo mount -o noatime /dev/md/data /data && sudo chown ubuntu /data
log "drives: $(lsblk -dno MODEL /dev/nvme2n1) x2; $(lscpu | sed -n 's/^Model name: *//p'); kernel $(uname -r); bpftrace $(bpftrace --version 2>&1)"
# biohist self-test: the same backgrounding and SIGINT load.sh uses, 3 s; else the upstream static bpftrace
bt() { rm -f /tmp/bt.txt; sudo sh ~/tl/scripts/storage/biohist.sh /tmp/bt.txt 2> /tmp/bt.err & p=$!; sleep 3; dd if=/dev/md/data of=/dev/null bs=64k count=2000 iflag=direct 2>/dev/null; sudo pkill -INT -f 'bpftrace -q -o /tmp/bt.txt'; wait $p; log "biohist self-test ($(bpftrace --version 2>&1)): $(wc -c < /tmp/bt.txt 2>/dev/null || echo 0) B, $(grep -c '^@rq' /tmp/bt.txt 2>/dev/null) rq lines, acc: $(grep -c '^@acc' /tmp/bt.txt 2>/dev/null); err: $(head -c 600 /tmp/bt.err | tr '\n' ' ')"; grep -q '^@rq' /tmp/bt.txt 2>/dev/null; }
if ! bt; then
  v=$(curl -fsSL https://api.github.com/repos/bpftrace/bpftrace/releases/latest | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)
  sudo curl -fsSL -o /usr/local/bin/bpftrace "https://github.com/bpftrace/bpftrace/releases/download/$v/bpftrace-x86_64" && sudo chmod +x /usr/local/bin/bpftrace && hash -r
  bt || log "biohist still empty with bpftrace $v"
fi
log fio; bash ~/eng/lite.sh > ~/fio_lite.md 2>&1; cat ~/fio_lite.md
ceil() { awk -v j=$1 -v s=$2 -v c=$3 -F'|' '$2 ~ " "j" " && $3 ~ s { gsub(/ \[.*/, "", $c); gsub(/ /, "", $c); print $c }' ~/fio_lite.md; }
export DISK_CEIL=riops=$(ceil rand4k_qd128_j16 read 5),wiops=$(ceil randw4k_qd32_j8 write 5),rmbs=$(ceil rand128k_qd32_j8 read 6),wmbs=$(ceil seqw1m_qd32_j4 write 6)
log "DISK_CEIL=$DISK_CEIL"
# the dataset must be the shared Rust base's (E2_DS, E2_SIGNABLE: its generate-state-bloat arguments)
export SD=/data/storage DS=${E2_DS:-bloat100gf} SIZE_MIB=102400 BLOAT_BALANCE=16777215 SIGNABLE=${E2_SIGNABLE:-} TXGEN_PATCH=scripts/storage/txgen-fast-signers.patch
sudo iptables -t raw -C PREROUTING -i lo -j NOTRACK 2>/dev/null || sudo iptables -t raw -I PREROUTING -i lo -j NOTRACK
sudo iptables -t raw -C OUTPUT -o lo -j NOTRACK 2>/dev/null || sudo iptables -t raw -I OUTPUT -o lo -j NOTRACK
log prep; sudo -E sh scripts/storage/stage100.sh prep tempolang@disk3 > ~/prep.log 2>&1 || { log prep failed; tail ~/prep.log; exit 1; }
log data; sudo -E sh scripts/storage/stage100.sh data > ~/data.log 2>&1 || { log data failed; exit 1; }
sudo sha256sum $SD/$DS/state_bloat.bin > ~/dump.sha256 &
B=$SD/bundle/tl-disk3
for i in 1 2 3; do for arm in A B; do
  d=1; [ $arm = B ] && d=0
  log "run e2$arm$i LOAD_DROP=$d"
  iostat -x -y -t 1 /dev/md/data /dev/nvme2n1 /dev/nvme3n1 > ~/iostat-e2$arm$i.txt 2>&1 & iop=$!
  sudo -E env VERIFY=0 FORCE=1 bash scripts/engine/xe_box.sh d3run e2$arm$i "$B" WORKLOAD=disk LOAD_DROP=$d LOAD_BIOHIST=1 TL_D3_R3_PROV=3 PHASES='cold warm' TPS=50000 > ~/run-e2$arm$i.log 2>&1 || log "e2$arm$i failed"
  kill $iop 2>/dev/null
  bash scripts/engine/xe_box.sh show e2$arm$i 2>&1 | tee -a ~/show.txt
done; done
# E2P: one profiled all-cold run (engine lead's question: does L read at queue depth ~1?): stage100 PROFILE=1 (perf cpu-clock + sched_switch -g of L during cold), iostat -x 1
log "run e2P1 LOAD_DROP=1 PROFILE=1"
iostat -x -y -t 1 /dev/md/data /dev/nvme2n1 /dev/nvme3n1 > ~/iostat-e2P1.txt 2>&1 & iop=$!
sudo -E env VERIFY=0 FORCE=1 PROFILE=1 PROFILE_AT=15 PROFILE_S=30 bash scripts/engine/xe_box.sh d3run e2P1 "$B" WORKLOAD=disk LOAD_DROP=1 LOAD_BIOHIST=1 TL_D3_R3_PROV=3 PHASES=cold TPS=50000 PROFILE=1 > ~/run-e2P1.log 2>&1 || log "e2P1 failed"
kill $iop 2>/dev/null
bash scripts/engine/xe_box.sh show e2P1 2>&1 | tee -a ~/show.txt
wait
mkdir -p ~/out && cp ~/fio_lite.md ~/show.txt ~/dump.sha256 ~/run-e2*.log ~/iostat-e2*.txt ~/prep.log ~/out/ 2>/dev/null
for t in e2A1 e2A2 e2A3 e2B1 e2B2 e2B3 e2P1; do l=$(cat $SD/results/$t.logname 2>/dev/null) || continue; mkdir -p ~/out/$t; cp $l ~/out/$t/node.log; cp $l.d/sum-* $l.d/disk-*.procs $l.d/bio-*.txt $l.d/bio-*.err $l.d/blocks-*.jsonl ~/out/$t/ 2>/dev/null; cp $SD/results/$t.store $SD/results/$t.jsonl ~/out/$t/ 2>/dev/null; grep -o 'final [a-z]* [0-9]*' $l | tail -1 > ~/out/$t/finalized; done
cp $SD/$DS/node-devnet/genesis.json $SD/$DS/counts ~/out/; cp -r $SD/results ~/out/sresults; for f in $SD/results/*.prof*; do [ -e "$f" ] && sudo perf script -i "$f" > ~/out/$(basename "$f").script 2>/dev/null; done
log done

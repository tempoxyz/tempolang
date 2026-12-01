#!/bin/sh
set -eu
L=/home/ubuntu/setup.log
exec >> $L 2>&1
echo "$(date -u +%T) start"
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance | sudo tee $g > /dev/null; done
echo "gov: $(cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor | sort | uniq -c)"
mkdir -p /home/ubuntu/tl && tar -xzf /home/ubuntu/src-3380.tgz -C /home/ubuntu/tl
cd /home/ubuntu/tl
export SD=/data/storage DS=bloat10gf SIZE_MIB=10240 BLOAT_BALANCE=16777215
sudo apt-get update -qq
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq build-essential clang pkg-config libssl-dev jq curl git util-linux python3 time sysstat strace mdadm "linux-tools-$(uname -r)" linux-tools-common > /dev/null 2>&1 || sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq build-essential clang pkg-config libssl-dev jq curl git util-linux python3 time sysstat strace mdadm > /dev/null
echo "$(date -u +%T) pkgs done; perf: $(command -v perf || echo none)"
sudo mdadm --create /dev/md/data --run --level=0 --raid-devices=2 /dev/nvme2n1 /dev/nvme3n1
sudo mkfs.ext4 -q -F -E lazy_itable_init=1,lazy_journal_init=1 /dev/md/data
sudo mkdir -p /data && sudo mount -o noatime /dev/md/data /data
sudo mkdir -p $SD && sudo chown -R ubuntu:ubuntu /data
mkdir -p $SD/bin $SD/src $SD/logs $SD/results $SD/bundle
echo "$(date -u +%T) disk done: $(df -h /data | tail -1)"
curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal > /dev/null
. /home/ubuntu/.cargo/env
git clone -q --depth 1 --branch tempo/v1.19.0 https://github.com/tempoxyz/tempo $SD/src/tempo
(cd $SD/src/tempo && CARGO_TARGET_DIR=$SD/target cargo build --locked -q -p tempo-xtask --release)
cp $SD/target/release/tempo-xtask $SD/bin/
echo "$(date -u +%T) xtask built"
t0=$(date +%s)
sh scripts/storage/setup.sh bloat10gf
echo "$(date -u +%T) data done $(( $(date +%s) - t0 ))s"
cat $SD/bloat10gf/counts
echo SETUPDONE

#!/bin/bash
# W3 pwe: box setup: governor + clock, build ONE bundle from wip/w3-pwsel 1fa0597eb
# (STATE_FILES=disk3 PIPE_PROPOSE=1), txgen, bloat10gf, import, Rust tempo base
exec > >(tee -a /home/ubuntu/setup.log) 2>&1
cd /home/ubuntu
SHA=1fa0597eba6e91395ed144d8caf13b9e9faf832a
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance | sudo tee $g > /dev/null; done 2>/dev/null
echo governor $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)
lscpu | grep -E 'Model name|^CPU\(s\)'; free -g | head -2; nproc
for t in 1 2 3; do
  pids=""; for i in $(seq 1 48); do ( while :; do :; done ) & pids="$pids $!"; done
  sleep 5; awk '/MHz/ { s += $4; n++ } END { printf "loaded_mhz=%.0f cpus=%d\n", s / n, n }' /proc/cpuinfo
  kill $pids; wait $pids 2>/dev/null
done
echo CLOCK_DONE $(date -u)
[ "$1" = clock ] && exit 0
set -ex
DEV=$(lsblk -dnbo NAME,SIZE,TYPE | awk '$3=="disk" && $2>3000000000000 {print $1}' | while read d; do [ -z "$(lsblk -no MOUNTPOINT /dev/$d | tr -d " \n")" ] && ! grep -q "$d" /proc/mdstat && echo $d; done | head -1)
if ! mountpoint -q /data; then sudo mkfs.ext4 -F -q -E lazy_itable_init=0,nodiscard /dev/$DEV; sudo mkdir -p /data; sudo mount -o noatime /dev/$DEV /data; sudo chown ubuntu:ubuntu /data; fi
echo DEV=$DEV; lsblk -dno NAME,MODEL /dev/$DEV
sudo iptables -t raw -A PREROUTING -i lo -j NOTRACK; sudo iptables -t raw -A OUTPUT -o lo -j NOTRACK
sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq build-essential clang libclang-dev pkg-config libssl-dev cmake protobuf-compiler jq git python3 > /dev/null || true
[ -x ~/.cargo/bin/cargo ] || curl -sSf https://sh.rustup.rs | sh -s -- -y -q --profile minimal
. ~/.cargo/env
cd ~ && rm -rf tempolang && git init -q tempolang && cd tempolang && git remote add origin https://github.com/tempoxyz/tempolang && git fetch -q --depth 80 origin $SHA && git checkout -q $SHA && git log --oneline -1
cd ~ && rm -rf txgen && git clone -q txgen.bundle txgen
(cd ~/txgen && CARGO_TARGET_DIR=/data/txgen-target cargo build --release -q -p txgen-tempo -p bench-cli > ~/txgen-build.log 2>&1; echo rc=$? >> ~/txgen-build.log) &
mkdir -p /data/bundles
[ -x /usr/local/bin/uv ] || (curl -LsSf https://astral.sh/uv/install.sh | sudo env UV_INSTALL_DIR=/usr/local/bin INSTALLER_NO_MODIFY_PATH=1 sh)
[ -x /usr/local/bin/nu ] || (curl -sSfL https://github.com/nushell/nushell/releases/download/0.117.0/nu-0.117.0-x86_64-unknown-linux-gnu.tar.gz | tar xz -C /tmp && sudo cp /tmp/nu-0.117.0-x86_64-unknown-linux-gnu/nu /usr/local/bin/nu)
(cd ~/tempolang && STATE_FILES=disk3 PIPE_PROPOSE=1 sh scripts/harness/pack.sh /data/bundles/tl-pp > ~/pack.log 2>&1; echo rc=$? >> ~/pack.log) &
export SD=/data/storage
mkdir -p $SD/bin $SD/src
[ -d $SD/src/tempo ] || git clone -q --depth 1 --branch tempo/v1.19.0 https://github.com/tempoxyz/tempo $SD/src/tempo
printf '#!/bin/sh\necho "tempo-zempo dummy"\n' > $SD/bin/tempo-zempo; chmod +x $SD/bin/tempo-zempo
cd ~/tempolang && sh scripts/storage/setup.sh bin
wait
cat ~/txgen-build.log; tail -5 ~/pack.log
ls -la /data/bundles /data/txgen-target/release/txgen-tempo /data/txgen-target/release/bench
head -c 600 /data/bundles/tl-pp | grep -a 'tempolang-bundle' || true
echo SETUP_PHASE1_DONE $(date -u)
export PATH=$SD/bin:$PATH
SIZE_MIB=10240 BLOAT_BALANCE=16777215 sh scripts/storage/setup.sh bloat10gf 2>&1 | tail -20
echo BLOAT_DONE $(date -u)
(DS=bloat10gf bash scripts/verify/rust_replay.sh base > ~/rrbase.log 2>&1; echo rc=$? >> ~/rrbase.log) &
export TL_FRONT_MAIN=/data/bundles/tl-pp
CPUS=0-7 MEM_CAP=24G COLD=1 sh scripts/storage/run.sh bloat10gf "import" tempolang@main 2>&1 | tail -20
for a in d3 pipe pwe pwsele; do rm -rf $SD/dd/tempolang@$a-bloat10gf; cp -al $SD/dd/tempolang@main-bloat10gf $SD/dd/tempolang@$a-bloat10gf; done
ls $SD/dd; df -h /data | tail -1
echo IMPORT_DONE $(date -u)
wait
tail -5 ~/rrbase.log
echo SETUP_DONE $(date -u)

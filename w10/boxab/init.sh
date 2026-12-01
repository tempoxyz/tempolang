#!/bin/bash
# box init for the W10 A/B: packages, clock gate first, then checkouts, setup, bundles
exec >> ~/init.log 2>&1
echo "$(date -u +%T) init start"
sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git build-essential jq curl bc xxd linux-tools-common linux-tools-$(uname -r) python3 >/dev/null 2>&1
echo "$(date -u +%T) apt rc=$?"
for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance | sudo tee $g >/dev/null; done
pids=; for c in 0 1 2 3 4 5 6 7; do taskset -c $c sh -c 'while :; do :; done' & pids="$pids $!"; done
sleep 3; m=$(sudo turbostat --quiet --show CPU,Bzy_MHz --num_iterations 1 --interval 3 2>/dev/null | awk '$1 ~ /^[0-7]$/ { if (min == "" || $2+0 < min) min = $2+0 } END { printf "%d", min+0 }')
kill $pids; echo "$m" > ~/gate0; echo "$(date -u +%T) gate0 $m MHz"
[ "$m" -ge 3900 ] || { echo "GATE FAIL"; exit 1; }
/usr/bin/git clone -q https://github.com/tempoxyz/tempolang.git ~/tl && cd ~/tl && /usr/bin/git fetch -q origin wip/w10-os3 &&
  /usr/bin/git worktree add -q ~/A 491b8a7c2 && /usr/bin/git worktree add -q ~/B 6d0577494881c2396daba4bc8fcc6d39570900b8 || { echo "clone failed"; exit 1; }
(cd ~/A && sh scripts/bootstrap.sh > ~/boot_A.log 2>&1) & (cd ~/B && sh scripts/bootstrap.sh > ~/boot_B.log 2>&1) & wait
echo "$(date -u +%T) bootstrap done"
devs=$(for d in /dev/nvme*n1; do [ -b $d ] && [ "$(lsblk -no NAME $d | wc -l)" = 1 ] && [ -z "$(lsblk -no FSTYPE,MOUNTPOINT $d | tr -d ' \n')" ] && echo $d; done | tr '\n' ' ')
[ -n "$devs" ] || devs=$(for d in /dev/sd?; do [ "$(lsblk -no NAME $d | wc -l)" = 1 ] && [ -z "$(lsblk -no FSTYPE,MOUNTPOINT $d | tr -d ' \n')" ] && echo $d; done | tr '\n' ' ')
echo "data devs: $devs"
mkdir -p ~/bund ~/runlogs
cd ~/A && sudo -E env DATA_DEVS="$devs" bash scripts/engine/xe_box.sh setup > ~/setup.log 2>&1; echo "setup rc=$?" >> ~/setup.log
sudo chown -R ubuntu: /data/storage
echo "$(date -u +%T) setup done: $(tail -1 ~/setup.log)"
for X in A B; do (cd ~/$X; for p in 0 544 2736 2992; do
  TL_TEXT_PAD=$p STATE_FILES=xe bash scripts/engine/xe_box.sh pack ~/bund/xe-$X-$p > ~/bund/xe-$X-$p.log 2>&1; echo "xe $X $p rc=$?" >> ~/bund/status
  TL_TEXT_PAD=$p TL_SYMS=1 sh scripts/harness/pack.sh ~/bund/d3-$X-$p > ~/bund/d3-$X-$p.log 2>&1; echo "d3 $X $p rc=$?" >> ~/bund/status
done) & done; wait
cd ~/A; SD=/data/storage; VF=$SD/bundle-verify-full-$(git rev-parse --short=12 HEAD)
[ -x $VF ] || FULL_R3=1 STATE_FILES=full sh scripts/harness/pack.sh $VF > ~/runlogs/vfull.log 2>&1
echo "$(date -u +%T) vfull rc=$?"
SD=$SD DS=bloat1gf RETH=$SD/bin/tempo-reth bash scripts/verify/rust_replay.sh base > ~/runlogs/rbase1.log 2>&1
echo "$(date -u +%T) rbase1 rc=$?"
echo "$(date -u +%T) INIT DONE"

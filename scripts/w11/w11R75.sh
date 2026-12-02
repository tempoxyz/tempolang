#!/bin/bash
# W11 75 GiB A/B, box R (Rust 1.19.0 + rr_patch replay). Env: SHA
set -u
L=~/w11R.log; log(){ echo "== $(date -u +%H:%M:%S) $*" >> $L; }
sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git xfsprogs mdadm >/dev/null 2>&1
/usr/bin/git clone -q https://github.com/tempoxyz/tempolang ~/tl && cd ~/tl && /usr/bin/git checkout -q $SHA
log "head $(/usr/bin/git rev-parse HEAD)"
sudo mdadm --create /dev/md/data --run --level=0 --raid-devices=2 /dev/nvme2n1 /dev/nvme3n1 >> $L 2>&1
sudo mkfs.xfs -q -f -m reflink=1 /dev/md/data && sudo mkdir -p /data && sudo mount -o noatime /dev/md/data /data && sudo mkdir -p /data/storage
export SD=/data/storage DS=bloat75gf SIZE_MIB=76800 BLOAT_BALANCE=16777215
ph=/home/ubuntu/placeholder; printf '#!/bin/sh\nexit 0\n' > $ph; chmod +x $ph
sudo -E env TL_FRONT_DISK3=$ph TXGEN_TEMPO_BIN=$ph TXGEN_BENCH_BIN=$ph sh scripts/storage/stage100.sh prep >> $L 2>&1 || { log PREP_FAIL; exit 1; }
( sudo -E bash scripts/verify/rust_replay.sh build-rrp > ~/build-rrp.log 2>&1 ) &
sudo -E sh scripts/storage/stage100.sh data >> $L 2>&1 || { log DATA_FAIL; exit 1; }
sha256sum $SD/bloat75gf/*.bin 2>/dev/null | head -2 >> $L
log base; sudo -E env RETH=$SD/bin/tempo-reth bash scripts/verify/rust_replay.sh base >> $L 2>&1 || { log BASE_FAIL; exit 1; }
wait; log "rrp patched count $(grep -c TEMPO_RR_INCREMENTAL $SD/bin/tempo-1.19.0-rrp)"
sudo -E env RR_INCR=1 RETH=$SD/bin/tempo-1.19.0-rrp bash scripts/verify/rust_replay.sh check-base --root $SD/results/checkbase-root >> $L 2>&1; log "checkbase rc=$?"
log SETUP_DONE

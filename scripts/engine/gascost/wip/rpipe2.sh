#!/bin/bash
# box R: Rust 1.19.0 base for bloat75gf, rr_patch build, check-base --root, then replays of ~/chains/* once ~/chains/ready exists
cd ~/tempolang; export SD=/data/storage DS=bloat75gf SIZE_MIB=76800 BLOAT_BALANCE=16777215
printf '#!/bin/sh\nexit 0\n' > /tmp/ph; chmod +x /tmp/ph
sudo -E env BIN_FROM=/home/ubuntu/pre/bin TL_FRONT_DISK3=/tmp/ph sh scripts/storage/stage100.sh prep > ~/r.log 2>&1 && sudo -E sh scripts/storage/stage100.sh data >> ~/r.log 2>&1 || { echo PIPE prep failed >> ~/r.log; exit 1; }
echo DATA $(date -u +%T) >> ~/r.log
( sudo -E env RETH=$SD/bin/tempo-reth bash scripts/verify/rust_replay.sh base > ~/base.log 2>&1; echo BASE_EXIT $? $(date -u +%T) >> ~/r.log ) &
( curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal > ~/rustup.log 2>&1; sudo -E env HOME=$HOME PATH=$HOME/.cargo/bin:$PATH bash scripts/verify/rust_replay.sh build-rrp > ~/rrp.log 2>&1; echo RRP_EXIT $? $(date -u +%T) >> ~/r.log ) &
wait
grep -q 'BASE_EXIT 0' ~/r.log && grep -q 'RRP_EXIT 0' ~/r.log || { echo PIPE base or rrp failed >> ~/r.log; exit 1; }
sudo -E env RR_INCR=1 RETH=$SD/bin/tempo-1.19.0-rrp bash scripts/verify/rust_replay.sh check-base --root $SD/cbroot > ~/cbroot.log 2>&1; echo "CBROOT_EXIT $? $(date -u +%T)" >> ~/r.log
grep -q 'CBROOT_EXIT 0' ~/r.log || exit 1
until [ -f ~/chains/ready ]; do sleep 5; done
while read t n; do ( sudo -E env RR_INCR=1 RETH=$SD/bin/tempo-1.19.0-rrp RR_BLOCKS=$n bash scripts/verify/rust_replay.sh run ~/chains/$t.store ~/chains/genesis.json $SD/rr-$t > ~/rr-$t.log 2>&1; echo "RR $t exit $? $(date -u +%T)" >> ~/r.log ) & done < ~/chains/ready
wait; echo RRDONE $(date -u +%T) >> ~/r.log

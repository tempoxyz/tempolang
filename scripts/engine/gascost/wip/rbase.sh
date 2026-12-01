#!/bin/bash
# The shared 100 GiB Rust 1.19.0 base: import bloat100gf's dump, check-base --root, upload a zstd tar of the datadir.
# Times every step into ~/b.log. Needs ~/pre/bin (tempo-reth, tempo-xtask, txgen-tempo, bench), ~/tempolang,
# ~/rt.urls (upload-rate test, 16 parts) and ~/up.urls (the snapshot, 2,000 parts of 256 MiB).
cd ~/tempolang; export SD=/data/storage DS=bloat100gf SIZE_MIB=102400 BLOAT_BALANCE=16777215
t() { echo "$* $(date -u +%T)" >> ~/b.log; }
printf '#!/bin/sh\nexit 0\n' > /tmp/ph; chmod +x /tmp/ph
t START
sudo -E env BIN_FROM=/home/ubuntu/pre/bin TL_FRONT_DISK3=/tmp/ph sh scripts/storage/stage100.sh prep > ~/prep.log 2>&1 || { t PREP_FAIL; exit 1; }
t PREP_DONE
sudo -E sh scripts/storage/stage100.sh data >> ~/prep.log 2>&1 || { t DATA_FAIL; exit 1; }
t DATA_DONE
( sudo -E env RETH=$SD/bin/tempo-reth bash scripts/verify/rust_replay.sh base > ~/base.log 2>&1; t BASE_EXIT $? ) &
( curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal > ~/rustup.log 2>&1; sudo -E env HOME=$HOME PATH=$HOME/.cargo/bin:$PATH bash scripts/verify/rust_replay.sh build-rrp > ~/rrp.log 2>&1; t RRP_EXIT $? ) &
( sha256sum $SD/$DS/state_bloat.bin > ~/dump.sha256; sha256sum $SD/$DS/genesis.json >> ~/dump.sha256; cp $SD/$DS/counts ~/dump.counts; t DUMPSHA ) &
( s0=$(date +%s.%N); head -c 4294967296 /dev/urandom | python3 -I ~/up.py ~/rt.urls ~/rt.etags 256 > ~/rt.out 2>&1; t RATETEST $(cat ~/rt.out) ) &
wait
grep -q 'BASE_EXIT 0' ~/b.log && grep -q 'RRP_EXIT 0' ~/b.log || { t PIPE_FAIL; exit 1; }
b=$(ls -d $SD/dd/rr-*-$DS | head -1); echo $b > ~/base.path; du -sb $b > ~/base.du
sudo -E env RR_INCR=1 RETH=$SD/bin/tempo-1.19.0-rrp bash scripts/verify/rust_replay.sh check-base --root $SD/cbroot > ~/cbroot.log 2>&1; t CBROOT_EXIT $?
grep -q 'CBROOT_EXIT 0' ~/b.log || exit 1
t UPLOAD_START
sudo tar -C $SD/dd -cf - $(basename $b) $(basename $b).dump.log | zstd -T0 -3 -q | python3 -I ~/up.py ~/up.urls ~/up.etags 256 > ~/up.out 2>&1
t UPLOAD_EXIT $? $(cat ~/up.out)

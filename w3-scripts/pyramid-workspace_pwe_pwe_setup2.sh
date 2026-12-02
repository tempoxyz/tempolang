#!/bin/bash
# W3 pwe: setup phase 2 (bloat10gf, import, Rust replay base)
exec > >(tee -a /home/ubuntu/setup2.log) 2>&1
cd /home/ubuntu/tempolang
. ~/.cargo/env
git log --oneline -1
cat ~/txgen-build.log; tail -3 ~/pack.log
ls -la /data/bundles /data/txgen-target/release/txgen-tempo /data/txgen-target/release/bench
head -c 2000 /data/bundles/tl-pp | grep -a 'tempolang-bundle' || true
export SD=/data/storage
export PATH=$SD/bin:$PATH
pkill -f 'while :; do :; done' 2>/dev/null
echo SETUP_PHASE1_DONE $(date -u)
SIZE_MIB=10240 BLOAT_BALANCE=16777215 sh scripts/storage/setup.sh bloat10gf 2>&1 | tail -20
echo BLOAT_DONE $(date -u)
(DS=bloat10gf bash scripts/verify/rust_replay.sh base > ~/rrbase.log 2>&1; echo rc=$? >> ~/rrbase.log) &
RRP=$!
export TL_FRONT_MAIN=/data/bundles/tl-pp
CPUS=0-7 MEM_CAP=24G COLD=1 sh scripts/storage/run.sh bloat10gf "import" tempolang@main 2>&1 | tail -20
for a in d3 pipe pwe pwsele; do rm -rf $SD/dd/tempolang@$a-bloat10gf; cp -al $SD/dd/tempolang@main-bloat10gf $SD/dd/tempolang@$a-bloat10gf; done
ls $SD/dd; df -h /data | tail -1
echo IMPORT_DONE $(date -u)
wait $RRP
tail -5 ~/rrbase.log
echo SETUP_DONE $(date -u)

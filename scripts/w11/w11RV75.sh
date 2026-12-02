#!/bin/bash
# On R after chains are copied into ~/stage (same layout as T's stage): place and verify all in parallel.
set -u
L=~/w11R.log; log(){ echo "== $(date -u +%H:%M:%S) $*" >> $L; }
export SD=/data/storage DS=bloat75gf
cd ~/stage && sha256sum -c SHA256SUMS > ~/stage.chk 2>&1; log "stage sha check rc=$?"
sudo mkdir -p $SD/results $SD/bloat75gf/node-devnet; sudo cp ~/stage/genesis.json $SD/bloat75gf/node-devnet/genesis.json
for t in s-a1 s-a2 s-a3 s-b1 s-b2 s-b3; do lg=$(cat ~/stage/$t/LOGPATH); sudo mkdir -p $(dirname $lg) $lg.d; for f in ~/stage/$t/$t.*; do sudo cp -r $f $SD/results/; done; sudo cp ~/stage/$t/$(basename $lg) $lg; [ -d ~/stage/$t/logd ] && sudo cp ~/stage/$t/logd/* $lg.d/; done
cd ~/tl
for t in s-a1 s-a2 s-a3 s-b1 s-b2 s-b3; do ( sudo -E env RR_INCR=1 VERIFY_RETH=$SD/bin/tempo-1.19.0-rrp VERIFY_TL=0 DS=bloat75gf bash scripts/engine/xe_box.sh verify $t > ~/verify-$t.log 2>&1; log "verified $t rc=$?" ) & done; wait
bash scripts/engine/xe_box.sh show s-a1 s-a2 s-a3 s-b1 s-b2 s-b3 >> $L 2>&1
log ALLDONE

#!/bin/bash
# box R (TL_D3X_SEALNB A/B at main 8e2178a17): xfs, bloat75gf, stock Rust tempo-reth 1.19.0 base import || build-rrp (native),
# check-base --root, then replay the chains in ~/chains (TAGS, at most RR_PAR=5 at once). Template: the TXRH A/B's r_all.sh.
set -u
exec >> ~/r_all.log 2>&1
ts() { date -u +%H:%M:%S; }
sudo apt-get update -qq >/dev/null 2>&1; sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git jq netcat-openbsd patch build-essential binutils >/dev/null 2>&1
cd ~ && { [ -d tlsrc ] || tar xzf ~/tlsrc.tgz; } && cd ~/tlsrc && git log --oneline -1 || { echo UNTAR FAILED; exit 1; }
export SD=/data/storage DS=bloat75gf SIZE_MIB=76800 BLOAT_BALANCE=16777215
RR="bash scripts/verify/rr75_twobox.sh"
TAGS=${TAGS:-"snb1d1 snb0d1"}
if [ ! -f ~/.r_prep ]; then
  echo "$(ts) xfs"; mountpoint -q /data || $RR xfs || { echo XFS FAILED; exit 1; }
  echo "$(ts) data"; t=$(date +%s)
  BIN_FROM=$HOME/binfrom $RR data || { echo DATA FAILED; exit 1; }
  echo "$(ts) data done $(( $(date +%s)-t )) s: $(cat $SD/$DS/dump.sha256)"
  grep -q 188029a52aa0af38b651a0685916af6ea13c1074b9770100ffcd819f4867db65 $SD/$DS/dump.sha256 || { echo DUMP SHA MISMATCH; exit 1; }
  sudo chown -R "$(id -un):" $SD/src 2>/dev/null
  ( t=$(date +%s); $RR build-rrp > ~/build-rrp.log 2>&1; echo "build-rrp rc=$? $(( $(date +%s)-t )) s $(ts)" >> ~/build-rrp.log ) &
  echo "$(ts) base start"; t=$(date +%s)
  $RR base > ~/base.log 2>&1 || { echo BASE FAILED; tail -20 ~/base.log; exit 1; }
  echo "$(ts) base done $(( $(date +%s)-t )) s"
  wait
  tail -3 ~/build-rrp.log; grep -q 'build-rrp rc=0' ~/build-rrp.log || { echo BUILD-RRP FAILED; exit 1; }
  n=$(strings $SD/bin/tempo-1.19.0-rrp | grep -c TEMPO_RR_INCREMENTAL); echo "TEMPO_RR_INCREMENTAL x$n"
  [ "$n" -gt 0 ] || { echo RRP NOT PATCHED; exit 1; }
  $RR check-base > ~/check-base.log 2>&1 || { echo CHECK-BASE FAILED; tail -20 ~/check-base.log; exit 1; }
  tail -5 ~/check-base.log
  echo "$(ts) check-base done"
  touch ~/.r_prep
fi
echo R_PREP_OK
until [ -f ~/chains.ready ]; do sleep 10; done
echo "$(ts) chains ready"
$RR stage-chains $HOME/chains > ~/stage.log 2>&1 || { echo STAGE FAILED; tail ~/stage.log; exit 1; }
echo "$(ts) replay start"
set -- $TAGS
while [ $# -gt 0 ]; do
  batch=; i=0; while [ $# -gt 0 ] && [ $i -lt ${RR_PAR:-5} ]; do batch="$batch $1"; shift; i=$((i+1)); done
  echo "$(ts) replay batch:$batch"
  $RR replay $batch >> ~/replay.log 2>&1; echo "$(ts) replay rc=$?"
done
tail -20 ~/replay.log
mkdir -p ~/rkeep
for t in $TAGS; do
  sudo cp $SD/results/$t.rust/result.json ~/rkeep/$t.rust.result.json 2>/dev/null
  sudo cp $SD/results/$t.rust.log ~/rkeep/ 2>/dev/null; sudo sh -c "cp $SD/results/$t.rust/*.log $HOME/rkeep/ 2>/dev/null"
  sudo cp $SD/results/$t.jsonl ~/rkeep/$t.v.jsonl 2>/dev/null
  cp ~/rv-$t.log ~/rkeep/ 2>/dev/null
  sudo -E bash scripts/engine/xe_box.sh show $t 2>&1 | tail -1 >> ~/rkeep/show.v.txt
done
cp ~/r_all.log ~/base.log ~/build-rrp.log ~/check-base.log ~/stage.log ~/replay.log ~/rkeep/ 2>/dev/null
sudo cp $SD/$DS/dump.sha256 ~/rkeep/ 2>/dev/null; sudo sh -c "cp $SD/dd/*.dump.log $SD/dd/*.init.log $HOME/rkeep/" 2>/dev/null
sudo cp -r $SD/results/checkbase-root ~/rkeep/ 2>/dev/null
sudo chown -R $(id -un) ~/rkeep
echo R_ALL_DONE

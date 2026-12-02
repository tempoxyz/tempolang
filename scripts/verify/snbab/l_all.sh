#!/bin/bash
# box L (TL_D3X_SEALNB A/B at main 8e2178a17): data, pack, setup, disk3 import,
# arm set 1 (TL_D3_NDB=0) and arm set 2 (TL_D3_NDB=1), each 6 x 300 s interleaved
# 1 0 0 1 1 0 (SEALNB), then the D1 check (2 x 30 s, TL_D3_NDB=1, SEALNB 1 then 0).
# Template: the TXRH A/B's l_all.sh. Every run: xe_box.sh gate first (>= 3900 MHz), node log kept.
set -u
exec >> ~/l_all.log 2>&1
ts() { date -u +%H:%M:%S; }
sudo apt-get update -qq >/dev/null 2>&1; sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git jq netcat-openbsd binutils >/dev/null 2>&1
cd ~ && { [ -d tlsrc ] || tar xzf ~/tlsrc.tgz; } && cd ~/tlsrc && git log --oneline -1 || { echo UNTAR FAILED; exit 1; }
export SD=/data/storage DS=bloat75gf SIZE_MIB=76800 BLOAT_BALANCE=16777215
B=$SD/bundle/snbab-8e2178a17
chmod +x ~/binfrom/*
if [ ! -f ~/.step_data ]; then
  echo "$(ts) prep start"; t=$(date +%s)
  sudo -E env BIN_FROM=$HOME/binfrom TL_FRONT_DISK3=/bin/true sh scripts/storage/stage100.sh prep || { echo PREP FAILED; exit 1; }
  echo "$(ts) prep done $(( $(date +%s)-t )) s"
  sudo chown "$(id -un):" "$SD"
  ( STATE_FILES=xe XE_COLD=disk3 bash scripts/engine/xe_box.sh pack "$B" > ~/pack.log 2>&1; echo "pack rc=$? $(ts)" >> ~/pack.log ) &
  echo "$(ts) data start"; t=$(date +%s)
  sudo -E sh scripts/storage/stage100.sh data || { echo DATA FAILED; exit 1; }
  echo "$(ts) data done $(( $(date +%s)-t )) s"
  ( sha256sum $SD/$DS/state_bloat.bin | sudo tee $SD/$DS/dump.sha256 > ~/dump.sha256; echo "sha done $(ts)" >> ~/dump.sha256.log ) &
  wait
  tail -3 ~/pack.log; grep -q 'pack rc=0' ~/pack.log || { echo PACK FAILED; exit 1; }
  sha256sum $B; cat ~/dump.sha256
  grep -q '^188029a52aa0af38' ~/dump.sha256 || { echo DUMP SHA MISMATCH; exit 1; }
  touch ~/.step_data
fi
if [ ! -f ~/.step_import ]; then
  [ -f "$SD/$DS/counts" ] || { echo "NO COUNTS"; exit 1; }
  sudo -E bash scripts/engine/xe_box.sh setup || { echo SETUP FAILED; exit 1; }
  echo "$(ts) setup done"
  echo "$(ts) import start"; t=$(date +%s)
  sudo -E env TL_FRONT_DISK3=$B GROUP=imp-d3 AXES=import sh scripts/storage/stage100.sh import tempolang@disk3 || { echo IMPORT FAILED; exit 1; }
  echo "$(ts) import done $(( $(date +%s)-t )) s"
  ls -la $SD/dd/
  touch ~/.step_import
fi
echo L_PREP_OK
gate() {
  local g m i
  for i in 1 2 3 4 5 6; do
    g=$(sudo -E bash scripts/engine/xe_box.sh gate 2>&1); m=$(echo "$g" | grep -o '[0-9]* MHz' | head -1 | cut -d' ' -f1)
    echo "$(ts) gate before $1 (try $i): $g"
    [ "${m:-0}" -ge 3900 ] && { echo "$m" > ~/gate_$1; return 0; }
    sleep 20
  done
  echo "${m:-0}" > ~/gate_$1; return 1
}
# tag ndb sealnb duration
RUNLIST=${RUNLIST:-"snb1n0a 0 1 300 snb0n0a 0 0 300 snb0n0b 0 0 300 snb1n0b 0 1 300 snb1n0c 0 1 300 snb0n0c 0 0 300
snb1n1a 1 1 300 snb0n1a 1 0 300 snb0n1b 1 0 300 snb1n1b 1 1 300 snb1n1c 1 1 300 snb0n1c 1 0 300
snb1d1 1 1 30 snb0d1 1 0 30"}
set -- $RUNLIST
while [ $# -ge 4 ]; do
  tag=$1 ndb=$2 v=$3 dur=$4; shift 4
  [ -f ~/.done_$tag ] && continue
  case $tag in *n1?) [ -f ~/.ndb_refused ] && { echo "$(ts) $tag skipped: an NDB=1 run opened with refusal 40"; continue; };; esac
  gate "$tag" || echo "$(ts) GATE LOW before $tag: $(cat ~/gate_$tag) MHz (ran anyway, marked)"
  t=$(date +%s)
  sudo -E bash scripts/engine/xe_box.sh d3run "$tag" "$B" DS=bloat75gf TPS=150000 CPUS=0-7 MEM_CAP=24G COLD=1 DURATION=$dur VERIFY=0 TL_XE_SRC=1 TL_D3_NDB=$ndb TL_D3X_SEALNB=$v > ~/run-$tag.log 2>&1
  echo "$(ts) $tag rc=$? $(( $(date +%s)-t )) s"
  lg=$(cat $SD/results/$tag.logname 2>/dev/null); [ -n "$lg" ] && sudo cp "$lg" $SD/results/$tag.nodelog
  sudo -E bash scripts/engine/xe_box.sh show "$tag" 2>&1 | tail -1
  if [ "$ndb" = 1 ] && sudo grep -q 'ndb refused at open: 40' $SD/results/$tag.nodelog 2>/dev/null; then
    echo "$(ts) $tag: NDB REFUSED 40 at open"; case $tag in *n1?) touch ~/.ndb_refused;; esac
  fi
  touch ~/.done_$tag
done
echo L_RUNS_DONE
mkdir -p ~/keep
for f in $SD/results/snb*; do case $f in *.store|*.chain) ;; *) sudo cp -r "$f" ~/keep/ 2>/dev/null;; esac; done
cp ~/run-*.log ~/gate_* ~/pack.log ~/dump.sha256 ~/keep/ 2>/dev/null; cp $B $B.syms ~/keep/ 2>/dev/null
for t in snb1n0a snb0n0a snb0n0b snb1n0b snb1n0c snb0n0c snb1n1a snb0n1a snb0n1b snb1n1b snb1n1c snb0n1c snb1d1 snb0d1; do sudo -E bash scripts/engine/xe_box.sh show $t 2>&1 | tail -1; done > ~/keep/show.txt
sudo chown -R $(id -un) ~/keep
cp ~/l_all.log ~/keep/
ls -la ~/keep | head -100; du -sh ~/keep
echo L_ALL_DONE

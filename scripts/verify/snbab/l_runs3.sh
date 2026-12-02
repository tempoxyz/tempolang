#!/bin/bash
# box L, runs part v3: as l_runs2.sh, plus a watchdog: once every txgen pipeline of a run has exited (exit-* files),
# it waits WD s (default 90) for the drain, then kills load_sum.py and xe_chain.sh if the run is still going (after the nonce
# ring fills under TL_D3_NDB=0 the node's RPC takes ~6 s a block, so load_sum's 1,800 block reads would take hours).
# The metrics then come from the node log (snb_parse.py), the same way for every run.
set -u
exec >> ~/l_all.log 2>&1
ts() { date -u +%H:%M:%S; }
cd ~/tlsrc || exit 1
export SD=/data/storage DS=bloat75gf
B=$SD/bundle/snbab-8e2178a17
END_BY=${END_BY:-$(date -d 2026-12-03T00:45:00Z +%s)}
post() {
  local tag=$1 ndb=$2
  lg=$(cat $SD/results/$tag.logname 2>/dev/null); [ -n "$lg" ] && sudo cp "$lg" $SD/results/$tag.nodelog
  sudo -E bash scripts/engine/xe_box.sh show "$tag" 2>&1 | tail -1 | sudo tee $SD/results/$tag.show
  if [ "$ndb" = 1 ] && sudo grep -q 'ndb refused at open: 40' $SD/results/$tag.nodelog 2>/dev/null; then
    echo "$(ts) $tag: NDB REFUSED 40 at open"; case $tag in *n1?) touch ~/.ndb_refused;; esac
  fi
  python3 -I ~/snb_parse.py $SD/results "$tag" 2>&1 | tee -a ~/metrics.jsonl
  touch ~/.done_$tag
}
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
watchdog() {
  local tag=$1 lg d n
  until lg=$(cat $SD/results/$tag.logname 2>/dev/null) && [ -n "$lg" ]; do sleep 2; pgrep -f "d3run $tag " > /dev/null || return; done
  d=$lg.d
  while :; do
    n=$(sudo sh -c "ls $d/exit-* 2>/dev/null | wc -l"); [ "${n:-0}" -ge 4 ] && break
    sleep 3; pgrep -f "d3run $tag " > /dev/null || return
  done
  echo "$(ts) $tag: txgen done"
  local t=0; while [ $t -lt ${WD:-90} ]; do sleep 3; t=$((t+3)); pgrep -f "d3run $tag " > /dev/null || return; done
  if pgrep -f "d3run $tag " > /dev/null; then
    echo "$(ts) $tag: watchdog: still going ${WD:-90} s after txgen ended; killing load_sum.py"
    sudo pkill -f load_sum.py; touch ~/.wd_$tag
    t=0; while [ $t -lt 30 ]; do sleep 3; t=$((t+3)); pgrep -f "d3run $tag " > /dev/null || return; done
    while pgrep -f "d3run $tag " > /dev/null; do
      pgrep -f xe_chain.sh > /dev/null && { echo "$(ts) $tag: watchdog: killing xe_chain.sh (the chain over RPC)"; sudo pkill -f xe_chain.sh; }
      pgrep -f load_sum.py > /dev/null && sudo pkill -f load_sum.py
      sleep 5
    done
  fi
}
for p in ${PENDING:-}; do
  t=${p%%:*}; n=${p##*:}
  while pgrep -f "d3run $t " > /dev/null; do sleep 5; done
  [ -f ~/.done_$t ] || { echo "$(ts) $t finished (in flight at the restart)"; post "$t" "$n"; }
done
while :; do
  next=$(while read -r t n v d; do [ -z "$t" ] && continue; [ -f ~/.done_$t ] || [ -f ~/.skip_$t ] || { echo "$t $n $v $d"; break; }; done < ~/runlist)
  [ -n "$next" ] || break
  set -- $next; tag=$1 ndb=$2 v=$3 dur=$4
  case $tag in *n1?) [ -f ~/.ndb_refused ] && { echo "$(ts) $tag skipped: an NDB=1 run opened with refusal 40"; touch ~/.skip_$tag; continue; };; esac
  est=$(( dur + 200 ))
  if [ $(( $(date +%s) + est )) -gt "$END_BY" ]; then echo "$(ts) $tag skipped: would end after the deadline (est $est s)"; touch ~/.skip_$tag; continue; fi
  gate "$tag" || echo "$(ts) GATE LOW before $tag: $(cat ~/gate_$tag) MHz (ran anyway, marked)"
  t0=$(date +%s)
  watchdog "$tag" &
  wdp=$!
  sudo -E bash scripts/engine/xe_box.sh d3run "$tag" "$B" DS=bloat75gf TPS=150000 CPUS=0-7 MEM_CAP=24G COLD=1 DURATION=$dur VERIFY=0 TL_XE_SRC=1 TL_D3_NDB=$ndb TL_D3X_SEALNB=$v > ~/run-$tag.log 2>&1
  echo "$(ts) $tag rc=$? $(( $(date +%s)-t0 )) s"
  kill $wdp 2>/dev/null; wait $wdp 2>/dev/null
  post "$tag" "$ndb"
  case $tag in *d1) [ -f ~/.done_snb1d1 ] && [ -f ~/.done_snb0d1 ] && [ ! -f ~/.d1packed ] && {
      rm -rf ~/chains; bash scripts/verify/rr75_twobox.sh pack-chains $HOME/chains snb1d1 snb0d1 > ~/pack-chains-d1.log 2>&1; echo "$(ts) pack-chains d1 rc=$?"; touch ~/.d1packed; };; esac
done
echo L_RUNS_DONE
mkdir -p ~/keep
for f in $SD/results/snb*; do case $f in *.store|*.chain) ;; *) sudo cp -r "$f" ~/keep/ 2>/dev/null;; esac; done
cp ~/run-*.log ~/gate_* ~/pack.log ~/dump.sha256 ~/runlist ~/pack-chains-d1.log ~/metrics.jsonl ~/keep/ 2>/dev/null; cp $B $B.syms ~/keep/ 2>/dev/null
sudo chown -R $(id -un) ~/keep
cp ~/l_all.log ~/keep/
ls -la ~/keep | head -100; du -sh ~/keep
echo L_ALL_DONE

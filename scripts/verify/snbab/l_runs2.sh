#!/bin/bash
# box L, runs part (restarted to re-read ~/runlist each iteration): finishes a d3run already in flight, then runs
# each line of ~/runlist (tag ndb sealnb duration) not done or skipped (~/.skip_TAG), gate first, node log kept.
# Deadline guard: a run is not started unless it ends (est.) before END_BY (epoch s) minus a margin.
set -u
exec >> ~/l_all.log 2>&1
ts() { date -u +%H:%M:%S; }
cd ~/tlsrc || exit 1
export SD=/data/storage DS=bloat75gf
B=$SD/bundle/snbab-8e2178a17
END_BY=${END_BY:-$(date -d 2026-12-03T00:44:00Z +%s)}
post() {
  local tag=$1 ndb=$2
  lg=$(cat $SD/results/$tag.logname 2>/dev/null); [ -n "$lg" ] && sudo cp "$lg" $SD/results/$tag.nodelog
  sudo -E bash scripts/engine/xe_box.sh show "$tag" 2>&1 | tail -1
  if [ "$ndb" = 1 ] && sudo grep -q 'ndb refused at open: 40' $SD/results/$tag.nodelog 2>/dev/null; then
    echo "$(ts) $tag: NDB REFUSED 40 at open"; case $tag in *n1?) touch ~/.ndb_refused;; esac
  fi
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
# the run in flight when the first script was stopped
for p in ${PENDING:-}; do
  t=${p%%:*}; n=${p##*:}
  while pgrep -f "d3run $t " > /dev/null; do sleep 5; done
  echo "$(ts) $t finished (in flight at the restart)"; post "$t" "$n"
done
while :; do
  next=$(while read -r t n v d; do [ -z "$t" ] && continue; [ -f ~/.done_$t ] || [ -f ~/.skip_$t ] || { echo "$t $n $v $d"; break; }; done < ~/runlist)
  [ -n "$next" ] || break
  set -- $next; tag=$1 ndb=$2 v=$3 dur=$4
  case $tag in *n1?) [ -f ~/.ndb_refused ] && { echo "$(ts) $tag skipped: an NDB=1 run opened with refusal 40"; touch ~/.skip_$tag; continue; };; esac
  est=$(( dur + 260 ))
  if [ $(( $(date +%s) + est )) -gt "$END_BY" ]; then echo "$(ts) $tag skipped: would end after the deadline (est $est s)"; touch ~/.skip_$tag; continue; fi
  gate "$tag" || echo "$(ts) GATE LOW before $tag: $(cat ~/gate_$tag) MHz (ran anyway, marked)"
  t0=$(date +%s)
  sudo -E bash scripts/engine/xe_box.sh d3run "$tag" "$B" DS=bloat75gf TPS=150000 CPUS=0-7 MEM_CAP=24G COLD=1 DURATION=$dur VERIFY=0 TL_XE_SRC=1 TL_D3_NDB=$ndb TL_D3X_SEALNB=$v > ~/run-$tag.log 2>&1
  echo "$(ts) $tag rc=$? $(( $(date +%s)-t0 )) s"
  post "$tag" "$ndb"
  case $tag in *d1) [ -f ~/.done_snb1d1 ] && [ -f ~/.done_snb0d1 ] && [ ! -f ~/.d1packed ] && {
      rm -rf ~/chains; bash scripts/verify/rr75_twobox.sh pack-chains $HOME/chains snb1d1 snb0d1 > ~/pack-chains-d1.log 2>&1; echo "$(ts) pack-chains d1 rc=$?"; touch ~/.d1packed; };; esac
done
echo L_RUNS_DONE
mkdir -p ~/keep
for f in $SD/results/snb*; do case $f in *.store|*.chain) ;; *) sudo cp -r "$f" ~/keep/ 2>/dev/null;; esac; done
cp ~/run-*.log ~/gate_* ~/pack.log ~/dump.sha256 ~/runlist ~/pack-chains-d1.log ~/keep/ 2>/dev/null; cp $B $B.syms ~/keep/ 2>/dev/null
while read -r t n v d; do [ -n "$t" ] && sudo -E bash scripts/engine/xe_box.sh show $t 2>&1 | tail -1; done < ~/runlist > ~/keep/show.txt
sudo chown -R $(id -un) ~/keep
cp ~/l_all.log ~/keep/
ls -la ~/keep | head -100; du -sh ~/keep
echo L_ALL_DONE

#!/bin/bash
# xe_box.sh: prepare a bench box for scripts/storage/load.sh runs of the
# in-memory node (tempolang@mem: STATE_FILES=full or xe bundles) on bloat1gf,
# and run one load with a /proc sample of every node process
# (docs/engine/xe_intake.md, the end-to-end runs). Run from a checkout's root
# as root (sudo -E), on an m4-metal-large box.
#   sudo -E bash scripts/engine/xe_box.sh setup            governor, loopback NOTRACK,
#                                                          stage100 prep + the bloat1gf data
#   bash scripts/engine/xe_box.sh gate                     the all-core clock on CPUS 0-7
#   STATE_FILES=xe bash scripts/engine/xe_box.sh pack OUT   scripts/harness/pack.sh with syms
#   sudo -E bash scripts/engine/xe_box.sh run TAG BUNDLE [VAR=value ...]
#                                                          one cold phase at TPS (150000) offered
#   bash scripts/engine/xe_box.sh show TAG...              tps, block p50/p99, oom, peak memory
# env: SD (/data/storage), DS (bloat1gf), TPS (150000), DURATION (60), MEM_CAP (24G:
# the scoreboard's; a larger cap is a diagnostic row).
# run's results: $SD/results/TAG.jsonl and TAG.load.tempolang@mem.out, the
# psamp snapshots ($SD/results/TAG.tree.jsonl, for loadprof/breakdown.py) and
# the node log's path in $SD/results/TAG.logname.
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R"
export SD=${SD:-/data/storage}
DS=${DS:-bloat1gf}
cmd=${1:?usage: xe_box.sh setup|gate|pack|run|show}; shift
case $cmd in
setup)
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
  # conntrack off on loopback for every arm (box overhead, not node work)
  iptables -t raw -C PREROUTING -i lo -j NOTRACK 2> /dev/null || iptables -t raw -I PREROUTING -i lo -j NOTRACK
  iptables -t raw -C OUTPUT -o lo -j NOTRACK 2> /dev/null || iptables -t raw -I OUTPUT -o lo -j NOTRACK
  # prep packs a disk3 bundle unless TL_FRONT_DISK3 names one: a placeholder
  ph=$SD/xe_box_placeholder; mkdir -p "$SD"; printf '#!/bin/sh\nexit 0\n' > "$ph"; chmod +x "$ph"
  env DS=$DS SIZE_MIB=1024 BLOAT_BALANCE=16777215 TL_FRONT_DISK3=$ph sh scripts/storage/stage100.sh prep &&
    env DS=$DS SIZE_MIB=1024 BLOAT_BALANCE=16777215 sh scripts/storage/stage100.sh data ;;
gate)
  pids=; for c in 0 1 2 3 4 5 6 7; do taskset -c $c sh -c 'while :; do :; done' & pids="$pids $!"; done
  sleep 3; turbostat --quiet --show CPU,Busy%,Bzy_MHz,PkgWatt --num_iterations 1 --interval 3 2>&1 | head -10
  kill $pids ;;
pack)
  out=${1:?pack OUT}; mkdir -p "$(dirname "$out")"; TL_SYMS=1 sh scripts/harness/pack.sh "$out" ;;
run)
  tag=${1:?run TAG BUNDLE}; bundle=${2:?run TAG BUNDLE}; shift 2
  export DS TL_FRONT_MEM=$bundle CPUS=0-7 MEM_CAP=${MEM_CAP:-24G} COLD=1 DURATION=${DURATION:-60} TXGEN_PIPES=4 TXGEN_CPUS=8-23,32-47 PROFILE=0 PHASES=cold
  # the imported datadir every run copies; a failed import can leave it empty
  imp="$SD/dd/tempolang@mem-$DS"
  [ -n "$(ls -A "$imp" 2> /dev/null)" ] || { rm -rf "$imp"; GROUP=imp-mem AXES=import sh scripts/storage/stage100.sh import tempolang@mem; }
  [ -n "$(ls -A "$imp" 2> /dev/null)" ] || { echo "xe_box: import of $DS failed ($imp is empty)" >&2; exit 1; }
  python3 scripts/engine/loadprof/psamp.py "$SD/results/$tag" 900 0.01 & sp=$!
  env "$@" TPS=${TPS:-150000} TXGEN_SEND_ARGS="--max-pending 0" GROUP=$tag sh scripts/storage/stage100.sh load tempolang@mem || echo "xe_box: load $tag failed" >&2
  kill $sp; wait $sp 2> /dev/null
  ls -t "$SD"/logs/load-tempolang-$DS-*.log | head -1 > "$SD/results/$tag.logname" ;;
show)
  for t in "$@"; do
    printf '%s' "$t"
    for m in tps block_p50_ms block_p99_ms blocks; do
      printf ' %s=%s' $m "$(grep -ho "\"metric\":\"$m\",\"value\":[0-9.]*" "$SD/results/$t.jsonl" 2> /dev/null | head -1 | sed 's/.*://')"
    done
    awk '$2 ~ /^load\.(oom|peak_rss_bytes|cgroup_peak_bytes)$/ { printf " %s=%s", substr($2, 6), $5 }' "$SD/results/$t.load.tempolang@mem.out" 2> /dev/null
    echo
  done ;;
*) echo "xe_box.sh: unknown command $cmd" >&2; exit 2 ;;
esac

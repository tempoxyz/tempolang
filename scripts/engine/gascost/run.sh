#!/bin/bash
# The gas cost model's box runs (docs/engine/gascost.md): per-op node cost of
# cold and warm reads and writes on disk3, one dataset per box. Run as root
# (sudo -E) from a checkout's root on an m4-metal-large box.
#   bash scripts/engine/gascost/run.sh setup        governor, loopback NOTRACK,
#                                                   stage100 prep, DS's data and
#                                                   its disk3 import
#   bash scripts/engine/gascost/run.sh arms N ARM... N interleaved rounds of the
#                                                   ARMs, rotated each round
#   bash scripts/engine/gascost/run.sh one TAG ARM  one load
# Arms (every one: PHASES=cold DURATION=$DURATION, one txgen pipe on
# TXGEN_CPUS, LOAD_ACCOUNTS senders, TL_D3X_LOG=1 for the stager's merge
# lines; samp.py beside it, its lines and d3run's output in $SD/gc):
#   H    WORKLOAD=hot at MTPS: warm reads and writes (the tip20 shape)
#   C0   WORKLOAD=cold LOAD_AMOUNT=0 at MTPS: a cold recipient balance read
#        (stored back unchanged) and its absent receive-policy read
#   C1   WORKLOAD=cold at MTPS: the same with the balance written (a cold write)
#   S1   C1 at STPS: all-cold traffic at the node's ceiling
#   S1K  S1 with TL_D3_MERGE_K=$MK: the merge window
#   SH   H at STPS
# Env: SD (/data/storage), DS (bloat10gf), SIZE_MIB (10240), BUNDLE
# ($SD/bundle/tl-disk3), MTPS (5000), STPS (50000), MK (96), DURATION (120),
# LOAD_ACCOUNTS (2000), TXGEN_CPUS (8-15,32-39), DEV (md127), VERIFY (0: 1 has
# Rust 1.19.0 replay each load's chain, xe_box.sh verify, without tempolang's own).
set -u
R=$(cd "$(dirname "$0")/../../.." && pwd); cd "$R" || exit 1
export SD=${SD:-/data/storage} DS=${DS:-bloat10gf} SIZE_MIB=${SIZE_MIB:-10240} BLOAT_BALANCE=${BLOAT_BALANCE:-16777215}
BUNDLE=${BUNDLE:-$SD/bundle/tl-disk3}; MTPS=${MTPS:-5000}; STPS=${STPS:-50000}; MK=${MK:-96}
DURATION=${DURATION:-120}; LA=${LOAD_ACCOUNTS:-2000}; TC=${TXGEN_CPUS:-8-15,32-39}; DEV=${DEV:-md127}
log() { echo "gascost $(date -u +%H:%M:%S): $*" >&2; }
arm_args() { # arm -> env words
  c="PHASES=cold DURATION=$DURATION TXGEN_PIPES=1 TXGEN_CPUS=$TC LOAD_ACCOUNTS=$LA TL_D3X_LOG=1"
  case $1 in
  H) echo "$c WORKLOAD=hot TPS=$MTPS" ;;
  C0) echo "$c WORKLOAD=cold LOAD_AMOUNT=0 TPS=$MTPS" ;;
  C1) echo "$c WORKLOAD=cold LOAD_AMOUNT=1 TPS=$MTPS" ;;
  S1) echo "$c WORKLOAD=cold LOAD_AMOUNT=1 TPS=$STPS" ;;
  S1K) echo "$c WORKLOAD=cold LOAD_AMOUNT=1 TPS=$STPS TL_D3_MERGE_K=$MK" ;;
  SH) echo "$c WORKLOAD=hot TPS=$STPS" ;;
  *) echo "gascost: unknown arm $1" >&2; return 1 ;;
  esac
}
one() { # tag arm
  a=$(arm_args "$2") || exit 2
  # a tag whose load reported its tps is done (a rerun of arms skips it)
  grep -q '"metric":"tps"' "$SD/results/$1.jsonl" 2> /dev/null && { log "$1: done before"; return 0; }
  mkdir -p "$SD/results" "$SD/gc"; s=$SD/gc/$1.samp.jsonl; rm -f "$s.stop"
  python3 -I "$R/scripts/engine/gascost/samp.py" "$s" "$DEV" 3600 & sp=$!
  log "$1 ($2): $a"
  # shellcheck disable=SC2086
  FORCE=1 DS=$DS VERIFY=${VERIFY:-0} VERIFY_TL=0 bash scripts/engine/xe_box.sh d3run "$1" "$BUNDLE" $a > "$SD/gc/$1.d3run.out" 2>&1 || log "$1: d3run failed"
  touch "$s.stop"; wait $sp 2> /dev/null
  log "$1 done: $(grep -o '"metric":"tps[^}]*' "$SD/results/$1.jsonl" 2> /dev/null | head -3 | tr '\n' ' ')"
}
cmd=${1:?setup|arms|one}; shift
case $cmd in
setup)
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
  iptables -t raw -C PREROUTING -i lo -j NOTRACK 2> /dev/null || iptables -t raw -I PREROUTING -i lo -j NOTRACK
  iptables -t raw -C OUTPUT -o lo -j NOTRACK 2> /dev/null || iptables -t raw -I OUTPUT -o lo -j NOTRACK
  TL_FRONT_DISK3=$BUNDLE sh scripts/storage/stage100.sh prep || exit 1
  sh scripts/storage/stage100.sh data || exit 1
  imp3=$SD/dd/tempolang@disk3-$DS
  [ -n "$(ls -A "$imp3" 2> /dev/null)" ] || { rm -rf "$imp3"; TL_FRONT_DISK3=$BUNDLE GROUP=imp-d3 AXES=import sh scripts/storage/stage100.sh import tempolang@disk3; } || exit 1
  log "setup done: $(du -sh "$imp3" | cut -f1) import" ;;
arms)
  n=${1:?arms N ARM...}; shift; k=$#
  for r in $(seq 1 "$n"); do
    i=0; while [ $i -lt $k ]; do
      j=$(( (i + r - 1) % k + 1 )); arm=${!j}
      one "gc-$DS-$arm-r$r" "$arm"; i=$((i + 1))
    done
  done ;;
one) one "$1" "$2" ;;
*) echo "usage: run.sh setup|arms N ARM...|one TAG ARM" >&2; exit 2 ;;
esac

#!/usr/bin/env bash
# ab.sh: the standard single-validator A/B bench (docs/BENCH.md). One recipe,
# one host setup, one steady-state window, interleaved pairs, a CI.
#
#   sudo bash scripts/bench/ab.sh host                 host setup + its line
#   bash scripts/bench/ab.sh pack LABEL REF            bundle of REF at $SD/ab/bundle-LABEL
#   sudo -E bash scripts/bench/ab.sh ab "A=BUNDLE [VAR=v ...]" "B=BUNDLE [VAR=v ...]"
#   bash scripts/bench/ab.sh sum [RUNID]               re-print a run's summary
#
# ab runs N (6) rounds; each round runs every arm once, the order reversed
# every other round (A B, B A, ...) so drift and warm-up hit both arms alike.
# Before each run: drop_caches, REST (15) seconds idle. Each run is
# "xe_box.sh run" with the standard recipe STD below (an arm's VAR=v words
# override it), turbostat sampling the node's CPUs for the run's real clock
# (run_mhz), then scripts/bench/steady.py's window over its blocks. Two arms
# on one bundle are an A/A: their spread is the noise floor.
#
# Output: $SD/ab/RUNID/{runs.tsv,sum.txt,host.txt,ARM-ROUND.log}; sum.txt is
# steady.py sum: per arm tps (the primary number), eq_block_ms (ms per block
# of the mean fill at that tps), p50/p90, sd/CV, 95% CI, run_mhz, and B - A
# paired by round with a verdict (win/loss only when its CI excludes 0).
# VERIFY_LAST=1 adds one run of the first arm with VERIFY=1 (the Rust replay
# of the chain it built, after its load) and records its verdict in
# verify.txt, with its steady window ("verified ... tps=": the number to
# compare with the rounds; show's own tps is the whole run's).
#
# Env: N (6), REST (15), RUNID (UTC date), BENCH_ENV (extra VAR=v for every
# arm), WARM_S/DRAIN_S (steady.py's window, 10/5), SD (/data/storage).
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R" || exit 1
export SD=${SD:-/data/storage}
N=${N:-6}; REST=${REST:-15}
# the standard recipe: the node on 24 cores of socket 0 (CPUs 0-23, their SMT
# siblings 96-119 left idle), txgen on socket 1 alone (on socket 0 it pulls
# the node's cores from ~3550 to ~2890 MHz under load), the 1 GiB-bloat
# dataset, the r3 root engine, no verify (VERIFY_LAST for one). Offered
# 520k tps (Dec 12 2026; was 420k), above the node's capacity, so the pool
# never runs dry and the window measures the node, not txgen (at 300k
# offered the steady tps is txgen's own rate, which differs box to box by
# ~4%; at 420k offered a node at 420-430k, 8a356b8, drained the ready queue
# and paced); 12 pipes x 400 accounts is the dump's 9,600 senders, whose
# funds last 34 s at 420k, so 27 s at 520k (DURATION=27: a 12 s window
# after steady.py's 10 s warm-up and 5 s drain). steady.py sum drops
# slow-clock runs (run_mhz 3% under the median, MHZ_DROP).
# steady.py counts stalls= (proposals that waited for transactions: 1-3
# a window at 420k) and sum prints FEED-BOUND for an arm with any.
# TXGEN_VALID_SECS=4: tip20's own 10 s expiring-nonce window caps expiring
# traffic at the ring's 3,000,000 / 10 s = 300k tx/s (docs/ENGINE.md
# section 10), so at 10 s the window measured the ring (304-307k, ~8 empty
# blocks), not the node; 4 s lifts the cap to 750k. TL_XE=4 (Dec 11 2026):
# the leader orders and the sealer Z builds the receipts and their root
# (docs/engine/xe_shard_exec.md section 6), +7.9% over TL_XE=3 at N=6; an
# arm's own TL_XE=3 runs the old mode (docs/BENCH.md). BENCH_RPC_BATCH=16
# (Dec 12 2026): bench send packs 16 calls a lane into one JSON-RPC batch
# request (txgen's BENCH_RPC_BATCH, TXGEN_REF in scripts/storage/stage100.sh),
# which a front worker stages call by call through xe (src-tl/xe/xe_in.tl
# xin_fw_tryb): the front's core time per transaction 24.0 -> 12.9 us and
# +2.6% tps at N=6 (then at the offered 420k); an arm's own BENCH_RPC_BATCH=1
# sends one call a request as before. An older bench ignores both variables.
# GATE_MIN: 100 MHz under the clock's cap (3200 under host's 3.3 GHz, 3700
# with BENCH_MAX_KHZ=0 on the 8488C's 3.8)
_cap=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2> /dev/null || echo 3800000)
GATE_MIN=${GATE_MIN:-$((_cap / 1000 - 100))}
# PRESET (default 40k, Dec 14 2026): bloat1gf40k's 40,000 senders, 32
# pipes x 600, offered 650k, so no arm reaches the offered rate (main
# 2bf936ba9: 450.7k, sd 1.4k over 6 runs; at 800k offered 438.0k at a
# ~60 MHz lower run clock;
# docs/BENCH.md). PRESET=520k runs the old recipe on bloat1gf, where nodes
# at or past ~520k measure the offered rate.
<<<<<<< c5ec2c45fa9fc1b480c5a514a8f1ae7d1aec6d21
# TL_X3_KW=2 (Dec 15 2026): the leader's hot-segment keys (xe/xe_x3.tl
# x3_keys_at's keccaks) split with 2 key workers (xe/xe_x4.tl x4k_*), as
# scripts/netbench/n4.sh runs. 8 interleaved rounds on c7i.metal-48xl, main
# 9d15962f4: unset 451.0k, TL_X3_KW=1 464.0k, TL_X3_KW=2 466.9k tx/s; 2 vs
# unset +3.5% (8/8 rounds), 2 vs 1 +0.6% (8/8); Rust replay OK. An arm's own
# TL_X3_KW=0 runs the leader alone.
=======
>>>>>>> 65fe2357f40af1996283ecf9e378c0e8153ca1a7
case ${PRESET:-40k} in
40k) STD=(DS=bloat1gf40k TPS=650000 TXGEN_PIPES=32 LOAD_ACCOUNTS=600) ;;
520k) STD=(DS=bloat1gf TPS=520000 TXGEN_PIPES=16 LOAD_ACCOUNTS=300) ;;
*) echo "ab.sh: PRESET=$PRESET: 40k or 520k" >&2; exit 2 ;;
esac
STD+=(DURATION=27 PHASES=cold COLD=1 CPUS=0-23 MEM_CAP=64G
  TXGEN_CPUS=48-95,144-191 TXGEN_VALID_SECS=4
  BENCH_RPC_BATCH=16 BENCH_MAX_CONCURRENT=400
  TL_XE=4 TL_XE_SRC=1 TL_FULL_R3=1 TL_X3_KW=2 GATE_MIN=$GATE_MIN VERIFY=0)
NODE_CPUS=0-23
die() { echo "ab.sh: $*" >&2; exit 1; }

host_line() {
  local gov cs thp nb irqb fs mhz
  gov=$(sort -u /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor 2> /dev/null | tr '\n' ',')
  cs=$(for s in /sys/devices/system/cpu/cpu0/cpuidle/state*; do [ -d "$s" ] && printf '%s:%s ' "$(cat "$s/name")" "$(cat "$s/disable")"; done)
  thp=$(sed 's/.*\[\(.*\)\].*/\1/' /sys/kernel/mm/transparent_hugepage/enabled 2> /dev/null)
  nb=$(cat /proc/sys/kernel/numa_balancing 2> /dev/null)
  irqb=$(systemctl is-active irqbalance 2> /dev/null)
  fs=$(stat -f -c %T "$SD" 2> /dev/null)
  mhz=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2> /dev/null)
  echo "host=$(hostname) cpu=\"$(lscpu | sed -n 's/^Model name: *//p' | head -1)\" kernel=$(uname -r) max_khz=$mhz governor=$gov cstates=\"$cs\" thp=$thp shmem=$(sed 's/.*\[\(.*\)\].*/\1/' /sys/kernel/mm/transparent_hugepage/shmem_enabled 2> /dev/null) numa_balancing=$nb irqbalance=$irqb sd_fs=$fs no_turbo=$(cat /sys/devices/system/cpu/intel_pstate/no_turbo 2> /dev/null)"
}

# What every run needs of the host, each as found now: one line for each
# thing that differs from what host sets up (empty when none). ab checks
# before every run and refuses to run on any (docs/BENCH.md "Host drift").
# First the processes an interrupted run leaves: killing ab.sh or xe_box.sh
# mid-run leaves the node (its ~74 processes, the leader busy at ~92% of a
# core on CPUs 0-23), its bench and txgen processes and the run's samplers
# (psamp.py every 10 ms, fwpd.py, turbostat) running: the next run's load
# then fails (its RPC port taken) or shares the node's cores with them
# (lone runs at 359-405k beside 452-462k, Dec 13 2026). host kills them.
host_stale() {
  pgrep -f 'sx_validator|txgen-tempo|/bin/bench send|loadprof/psamp.py|loadprof/fwpd.py|turbostat --quiet' 2> /dev/null | grep -v "^$$$" | head -1
}
host_drift() {
  local p; p=$(host_stale)
  [ -z "$p" ] || echo "stale bench processes (pid $p: an interrupted run's node, bench or txgen)"
  local cap=${BENCH_MAX_KHZ:-3300000} f v
  v=$(sed 's/.*\[\(.*\)\].*/\1/' /sys/kernel/mm/transparent_hugepage/shmem_enabled 2> /dev/null)
  [ "$v" = advise ] || echo "shmem_enabled=$v (want advise)"
  v=$(sed 's/.*\[\(.*\)\].*/\1/' /sys/kernel/mm/transparent_hugepage/enabled 2> /dev/null)
  [ "$v" = madvise ] || echo "thp=$v (want madvise)"
  v=$(cat /proc/sys/kernel/numa_balancing 2> /dev/null)
  [ "$v" = 0 ] || echo "numa_balancing=$v (want 0)"
  v=$(sort -u /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor 2> /dev/null | tr '\n' ',')
  [ "$v" = performance, ] || echo "governor=$v (want performance)"
  for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_max_freq; do
    if [ "$cap" = 0 ]; then
      [ "$(cat "$f")" = "$(cat "${f%/*}/cpuinfo_max_freq")" ] || { echo "max_khz=$(cat "$f") on ${f%/cpufreq/*} (want cpuinfo_max_freq)"; break; }
    else
      [ "$(cat "$f")" = "$cap" ] || { echo "max_khz=$(cat "$f") on ${f%/cpufreq/*} (want $cap)"; break; }
    fi
  done
  v=$(systemctl is-active irqbalance 2> /dev/null)
  [ "$v" != active ] || echo "irqbalance=active (want stopped)"
}

host_setup() {
  [ "$(id -u)" = 0 ] || die "host: run as root"
  [ "$(stat -f -c %T "$SD" 2> /dev/null)" = tmpfs ] || die "host: $SD is not tmpfs (an EBS-backed datadir is slower: docs/BENCH.md)"
  for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$g"; done
  # the clock pinned below turbo (BENCH_MAX_KHZ, 3300000; 0 lifts it): at
  # turbo the node's clock is an effect of its load (3394-3443 MHz across
  # runs, lower the busier the run) and the tps CV was 0.32-0.34%; capped at
  # 3.3 GHz every run sat at 3204-3211 MHz (docs/BENCH.md)
  local cap=${BENCH_MAX_KHZ:-3300000}
  for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_max_freq; do
    if [ "$cap" = 0 ]; then cat "${f%/*}/cpuinfo_max_freq" > "$f"; else echo "$cap" > "$f"; fi
  done
  [ ! -w /sys/devices/system/cpu/intel_pstate/no_turbo ] || echo 0 > /sys/devices/system/cpu/intel_pstate/no_turbo
  # every idle state on, C6 included: with C6 off the idle cores sit in C1E
  # and eat the package's turbo budget (the 8-core gate on an 8488C drops
  # from 3797 to 3200 MHz: docs/BENCH.md)
  for s in /sys/devices/system/cpu/cpu*/cpuidle/state*/disable; do echo 0 > "$s"; done
  echo madvise > /sys/kernel/mm/transparent_hugepage/enabled
  # shared memory's THP at advise: the node's wrapper (scripts/harness/
  # tempo, TL_SHMEM_THP) sets it before every node starts, so every run's
  # node had it; set here too so the first run's checks see what the rest
  # do (never measured the same: lone runs 458.1-461.5k never, 460.1-461.8k
  # advise, N=3, Dec 13 2026)
  echo advise > /sys/kernel/mm/transparent_hugepage/shmem_enabled
  # an interrupted run's node, bench and txgen processes (host_stale)
  pkill -f 'sx_validator|txgen-tempo|/bin/bench send|loadprof/psamp.py|loadprof/fwpd.py|turbostat --quiet' 2> /dev/null; sleep 2
  pkill -9 -f 'sx_validator|txgen-tempo|/bin/bench send|loadprof/psamp.py|loadprof/fwpd.py|turbostat --quiet' 2> /dev/null; sleep 1
  echo 0 > /proc/sys/kernel/numa_balancing
  # device interrupts off the node's cores and their SMT siblings
  systemctl stop irqbalance 2> /dev/null || :
  local keep; keep=$(python3 -c '
import os
n = os.cpu_count(); node = set(range(0, 24)) | set(range(96, 120))
m = 0
for c in range(n):
    if c not in node: m |= 1 << c
s = "%x" % m; s = s.zfill((len(s) + 7) // 8 * 8)
print(",".join(s[i:i + 8] for i in range(0, len(s), 8)))')
  for f in /proc/irq/*/smp_affinity; do echo "$keep" > "$f" 2> /dev/null || :; done
  host_line
  d=$(host_drift); [ -z "$d" ] || die "host: still off after setup: $(echo $d)"
}

case "${1:-}" in
host) host_setup ;;
pack)
  l=${2:?pack LABEL REF}; ref=${3:?pack LABEL REF}
  wt=$SD/ab/wt/$l; b=$SD/ab/bundle-$l
  rm -rf "$wt"; git worktree prune; git worktree add --detach "$wt" "$ref" > /dev/null || die "pack: no worktree of $ref"
  (cd "$wt" && STATE_FILES=xe bash scripts/engine/xe_box.sh pack "$b") || die "pack: $ref failed"
  echo "ab.sh: $l = $(git rev-parse --short "$ref") -> $b" ;;
ab)
  shift; [ $# -ge 1 ] || die "ab ARM=BUNDLE [VAR=v ...] ..."
  [ "$(id -u)" = 0 ] || die "ab: run as root (sudo -E): drop_caches, turbostat, xe_box run"
  [ "$(stat -f -c %T "$SD" 2> /dev/null)" = tmpfs ] || die "$SD is not tmpfs: run host first"
  d=$(host_drift); [ -z "$d" ] || die "host settings off (run host again): $(echo $d)"
  RUNID=${RUNID:-$(date -u +%Y%m%d-%H%M%S)}; O=$SD/ab/$RUNID; mkdir -p "$O"
  { host_line; echo "N=$N REST=$REST STD=${STD[*]} BENCH_ENV=${BENCH_ENV:-} head=$(git rev-parse --short HEAD 2> /dev/null)"; } > "$O/host.txt"
  arms=("$@"); : > "$O/runs.tsv"
  for a in "${arms[@]}"; do echo "arm $a" >> "$O/host.txt"; done
  cat "$O/host.txt"
  for ((r = 1; r <= N; r++)); do
    ord=("${arms[@]}")
    if [ $((r % 2)) = 0 ]; then ord=(); for ((i = ${#arms[@]} - 1; i >= 0; i--)); do ord+=("${arms[$i]}"); done; fi
    for spec in "${ord[@]}"; do
      read -r -a w <<< "$spec"; arm=${w[0]%%=*}; bundle=${w[0]#*=}; extra=("${w[@]:1}")
      tag=ab-$RUNID-$arm-$r
      # a setting that drifted mid-ab (another script, another lane's setup)
      # stops the ab here: its later runs would not compare with the earlier
      d=$(host_drift); [ -z "$d" ] || die "round $r $arm: host settings drifted (run host again, then a new ab): $(echo $d)"
      sync; echo 3 > /proc/sys/vm/drop_caches; sleep "$REST"
      tsf=$O/$arm-$r.turbostat
      turbostat --quiet --cpu "$NODE_CPUS" --show Busy%,Bzy_MHz --interval 2 > "$tsf" 2>&1 & tp=$!
      # shellcheck disable=SC2086
      env FORCE=1 "${STD[@]}" ${BENCH_ENV:-} "${extra[@]}" bash scripts/engine/xe_box.sh run "$tag" "$bundle" > "$O/$arm-$r.log" 2>&1
      kill "$tp" 2> /dev/null; wait "$tp" 2> /dev/null
      # run_mhz: the median Bzy_MHz of the node CPUs' summary rows while busy
      mhz=$(awk '$1 ~ /^[0-9.]+$/ && $1 + 0 > 5 { print $2 }' "$tsf" | sort -n | awk '{ v[NR] = $1 } END { print (NR ? v[int((NR + 1) / 2)] : 0) }')
      j=$SD/results/$tag.jsonl
      gate=$(grep -ho '"metric":"gate_mhz","value":[0-9.]*' "$j" 2> /dev/null | tail -1 | sed 's/.*://')
      valid=$(grep -ho '"metric":"valid","value":[0-9]*' "$j" 2> /dev/null | tail -1 | sed 's/.*://')
      bl=$(cat "$SD/results/$tag.logname" 2> /dev/null).d/blocks-cold.jsonl
      st=$(python3 scripts/bench/steady.py run "$bl" 2> /dev/null)
      g() { echo "$st" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
      [ -n "$st" ] || valid=0
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$r" "$arm" "$tag" "$(g tps)" "$(g eq_block_ms)" "$(g block_p50_ms)" "$(g block_p90_ms)" "${gate:-0}" "${valid:-0}" "$mhz" "$(g stalls)" >> "$O/runs.tsv"
      echo "ab.sh: round $r $arm: $st gate=${gate:-?} run_mhz=$mhz valid=${valid:-0}"
      # the run's store (~3.5 GB on the tmpfs a run): 50-odd runs filled the
      # 200G $SD on Dec 12 2026 and the rest of that ab came back empty
      [ "${KEEP_STORE:-0}" = 1 ] || rm -f "$SD/results/$tag.store"
    done
  done
  if [ "${VERIFY_LAST:-0}" = 1 ]; then
    read -r -a w <<< "${arms[0]}"; arm=${w[0]%%=*}; bundle=${w[0]#*=}
    tag=ab-$RUNID-$arm-verify
    # shellcheck disable=SC2086
    env FORCE=1 "${STD[@]}" ${BENCH_ENV:-} "${w[@]:1}" VERIFY=1 bash scripts/engine/xe_box.sh run "$tag" "$bundle" > "$O/$arm-verify.log" 2>&1
    GATE_MIN=$GATE_MIN bash scripts/engine/xe_box.sh show "$tag" | tee "$O/verify.txt"
    # show's tps is load's whole-run number (first to last block with a
    # transaction: the ramp and the drain in it, ~330k beside a ~346k window
    # at 4 s); the verified headline is the rounds' own steady window over
    # the verified run's blocks, given only when show's tps carries no label
    # (Rust replayed every block)
    st=$(python3 scripts/bench/steady.py run "$(cat "$SD/results/$tag.logname" 2> /dev/null).d/blocks-cold.jsonl" 2> /dev/null)
    vt=$(sed -n 's/.* tps=\([^ ]*\) .*/\1/p' "$O/verify.txt" | head -1)
    case $vt in '' | *[!0-9.]*) echo "ab.sh: verify $arm: not verified (tps=$vt): steady $st" | tee -a "$O/verify.txt" ;;
    *) echo "ab.sh: verify $arm: verified $st whole_run_tps=$vt" | tee -a "$O/verify.txt" ;; esac
  fi
  python3 scripts/bench/steady.py sum "$O/runs.tsv" | tee "$O/sum.txt"
  echo "ab.sh: $O" ;;
sum)
  RUNID=${2:-$(ls -t "$SD/ab" | grep -v '^wt$' | grep -v '^bundle-' | head -1)}
  python3 scripts/bench/steady.py sum "$SD/ab/$RUNID/runs.tsv" ;;
*) sed -n '2,25p' "$0"; exit 2 ;;
esac

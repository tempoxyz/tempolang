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
#   bash scripts/engine/xe_box.sh show TAG...              tps, block p50/p99, oom, peak memory, import
#   sudo -E bash scripts/engine/xe_box.sh verify TAG       the run's chain (read over its RPC before
#                                                          the node stopped: load.sh LOAD_CHAIN)
#                                                          imported by a STATE_FILES=full validator
#                                                          from the same datadir, every root
#                                                          checked: all_ok, or the first bad block
#                                                          and its code; run does it after each load
# env: SD (/data/storage), DS (bloat1gf), TPS (150000), DURATION (60), MEM_CAP (24G:
# the scoreboard's; a larger cap is a diagnostic row), VERIFY (1: run verifies
# its load's chain; 0 skips), VERIFY_BUNDLE (the STATE_FILES=full bundle that
# imports it, packed into $SD/bundle-verify-full when absent).
# run's results: $SD/results/TAG.jsonl and TAG.load.tempolang@mem.out, the
# psamp snapshots ($SD/results/TAG.tree.jsonl, for loadprof/breakdown.py) and
# the node log's path in $SD/results/TAG.logname.
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R"
export SD=${SD:-/data/storage}
DS=${DS:-bloat1gf}
cmd=${1:?usage: xe_box.sh setup|gate|pack|run|show|verify}; shift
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
  rm -f "$SD/results/$tag.chain" "$SD/results/$tag.chain.br"
  env "$@" LOAD_CHAIN="$SD/results/$tag.chain" TPS=${TPS:-150000} TXGEN_SEND_ARGS="--max-pending 0" GROUP=$tag sh scripts/storage/stage100.sh load tempolang@mem || echo "xe_box: load $tag failed" >&2
  kill $sp; wait $sp 2> /dev/null
  ls -t "$SD"/logs/load-tempolang-$DS-*.log | head -1 > "$SD/results/$tag.logname"
  # every xe row carries its chain's import by a full validator
  [ "${VERIFY:-1}" = 0 ] || bash "$0" verify "$tag" ;;
verify)
  tag=${1:?verify TAG}
  c=$SD/results/$tag.chain
  [ -s "$c.br" ] || { echo "xe_box: verify $tag: no chain ($c.br: load.sh's LOAD_CHAIN)" >&2; exit 1; }
  full=${VERIFY_BUNDLE:-$SD/bundle-verify-full}
  [ -x "$full" ] || STATE_FILES=full sh scripts/harness/pack.sh "$full" > "$SD/results/$tag.verify.pack" 2>&1 ||
    { echo "xe_box: verify $tag: packing the full bundle failed ($SD/results/$tag.verify.pack)" >&2; exit 1; }
  # the state the load's node started on: the imported datadir, regenesised
  # onto the dataset's lone devnet (scripts/storage/load.sh)
  imp=$SD/dd/tempolang@mem-$DS; nd=$SD/$DS/node-devnet; vd=$SD/dd/verify-$tag; vo=$SD/results/$tag.verify
  [ -n "$(ls -A "$imp" 2> /dev/null)" ] || { echo "xe_box: verify $tag: no imported datadir $imp" >&2; exit 1; }
  rm -rf "$vd"; cp -a "$imp" "$vd"
  "$full" regenesis --chain "$nd/genesis.json" --datadir "$vd" --sync-validator-config-v2 > "$vo.regenesis" 2>&1 ||
    { echo "xe_box: verify $tag: regenesis failed ($vo.regenesis)" >&2; rm -rf "$vd"; exit 1; }
  # the harness's node input for that datadir (tempo node --tl.dry-run) and
  # its validator, following only (no share), with the chain's blocks after:
  # it imports them (catch-up) and stops at the input's end
  "$full" node --datadir "$vd" --chain "$nd/genesis.json" --consensus.signing-key "$nd/127.0.0.1:8000/signing.key" \
    --consensus.listen-address 127.0.0.1:18990 --tl.dry-run > "$vo.dry" 2> "$vo.dryerr" || { echo "xe_box: verify $tag: dry run failed ($vo.dryerr)" >&2; exit 1; }
  in=$(sed -n 's/.*node input \([^ ]*\) (.*/\1/p' "$vo.dryerr" | head -1)
  read -r bin port _ _ g _ < "$vo.dry"
  sk=$(tr -d ' \n\r' < "$nd/127.0.0.1:8000/signing.key"); sk=${sk#0x}
  [ -s "$in" ] && [ -x "$bin" ] || { echo "xe_box: verify $tag: no node input or validator from the dry run ($vo.dry)" >&2; exit 1; }
  n=$(tail -1 "$c" | awk '{ print $1 }'); h=$(tail -1 "$c" | awk '{ print substr($2, 3) }')
  t0=$(date +%s)
  { grep -v '^H ' "$in"; cat "$c.br"; } | "$bin" "$port" "$sk" - "$g" 0 > "$vo.out" 2> "$vo.err" || :
  rm -rf "$vd"
  if grep -q "^node: caught up to $n $h\$" "$vo.out"; then
    ok=1; bad=0; code=0; echo "xe_box: verify $tag: imported blocks 1..$n, every root checked: all_ok ($(( $(date +%s) - t0 )) s)"
  else
    ok=0; bad=$(sed -n 's/^node: catch-up failed at \([0-9]*\) code \([0-9]*\).*/\1/p' "$vo.out" | head -1)
    code=$(sed -n 's/^node: catch-up failed at \([0-9]*\) code \([0-9]*\).*/\2/p' "$vo.out" | head -1)
    echo "xe_box: verify $tag: FAIL: the import of 1..$n stopped at block ${bad:-?} (code ${code:-?}): $vo.out"
  fi
  printf '{"metric":"import_ok","value":%s}\n{"metric":"import_first_bad","value":%s}\n{"metric":"import_code","value":%s}\n' "$ok" "${bad:-0}" "${code:-0}" >> "$SD/results/$tag.jsonl"
  [ "$ok" = 1 ] ;;
show)
  for t in "$@"; do
    printf '%s' "$t"
    for m in tps block_p50_ms block_p99_ms blocks import_ok import_first_bad; do
      printf ' %s=%s' $m "$(grep -ho "\"metric\":\"$m\",\"value\":[0-9.]*" "$SD/results/$t.jsonl" 2> /dev/null | head -1 | sed 's/.*://')"
    done
    awk '$2 ~ /^load\.(oom|peak_rss_bytes|cgroup_peak_bytes)$/ { printf " %s=%s", substr($2, 6), $5 }' "$SD/results/$t.load.tempolang@mem.out" 2> /dev/null
    echo
  done ;;
*) echo "xe_box.sh: unknown command $cmd" >&2; exit 2 ;;
esac

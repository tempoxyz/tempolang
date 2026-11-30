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
#                                                          one cold phase at TPS (150000) offered;
#                                                          fails when a front worker's Private_Dirty
#                                                          passes FWPD_MAX_KB (loadprof/fwpd.py)
#   bash scripts/engine/xe_box.sh show TAG...              tps, block p50/p99, oom, peak memory, import
#   sudo -E bash scripts/engine/xe_box.sh d3run TAG BUNDLE [VAR=value ...]
#                                                          the same over disk3 (tempolang@disk3, BUNDLE a
#                                                          v2 bundle: disk3's or xe over disk3's,
#                                                          scripts/harness/pack.sh) on DS's datadir v2
#                                                          import, then verify as run does (the full
#                                                          validator starts from a tempolang@mem import
#                                                          of the same dataset, made once)
#   sudo -E bash scripts/engine/xe_box.sh verify TAG       the run's block store (kept by load.sh's
#                                                          LOAD_STORE) replayed by a STATE_FILES=full
#                                                          validator from the same datadir, every
#                                                          block executed and its roots checked:
#                                                          all_ok, or the first bad block and its
#                                                          code; run does it after each load
# env: SD (/data/storage), DS (bloat1gf), TPS (150000), DURATION (60), MEM_CAP (24G:
# the scoreboard's; a larger cap is a diagnostic row), VERIFY (1: run verifies
# its load's chain; 0 skips), VERIFY_BUNDLE (the STATE_FILES=full bundle that
# imports it, packed into $SD/bundle-verify-full when absent), FWPD_MAX_KB
# (32768: a front worker keeps only its buffers' touched pages; huge pages on
# its per-connection buffers once took 300 MB each).
# run's results: $SD/results/TAG.jsonl and TAG.load.tempolang@mem.out, the
# psamp snapshots ($SD/results/TAG.tree.jsonl, for loadprof/breakdown.py) and
# the node log's path in $SD/results/TAG.logname.
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R"
export SD=${SD:-/data/storage}
DS=${DS:-bloat1gf}
cmd=${1:?usage: xe_box.sh setup|gate|pack|run|d3run|show|verify}; shift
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
  rm -f "$SD/results/$tag.fwpd" "$SD/results/$tag.fwpd.stop"
  python3 scripts/engine/loadprof/fwpd.py "$SD/results/$tag" 900 2 & fp=$!
  rm -f "$SD/results/$tag.store"
  env "$@" LOAD_STORE="$SD/results/$tag.store" TPS=${TPS:-150000} TXGEN_SEND_ARGS="--max-pending 0" GROUP=$tag sh scripts/storage/stage100.sh load tempolang@mem || echo "xe_box: load $tag failed" >&2
  kill $sp; wait $sp 2> /dev/null
  touch "$SD/results/$tag.fwpd.stop"; wait $fp 2> /dev/null
  ls -t "$SD"/logs/load-tempolang-$DS-*.log | head -1 > "$SD/results/$tag.logname"
  # a front worker's private memory (loadprof/fwpd.py): its buffers' touched
  # pages only, at most FWPD_MAX_KB (32 MiB)
  fw=$(awk '$1 == "fw_private_dirty_max_kb" { print $2 }' "$SD/results/$tag.fwpd" 2> /dev/null)
  printf '{"metric":"fw_private_dirty_max_kb","value":%s}\n' "${fw:-0}" >> "$SD/results/$tag.jsonl"
  fwfail=0
  if [ "${fw:-0}" -gt "${FWPD_MAX_KB:-32768}" ]; then echo "xe_box: $tag: FAIL: a front worker held ${fw} kB private (over ${FWPD_MAX_KB:-32768})" >&2; fwfail=1; fi
  # every xe row carries its chain's import by a full validator
  vr=0; [ "${VERIFY:-1}" = 0 ] || bash "$0" verify "$tag" || vr=1
  [ "$fwfail" = 0 ] && [ "$vr" = 0 ] ;;
d3run)
  tag=${1:?d3run TAG BUNDLE}; bundle=${2:?d3run TAG BUNDLE}; shift 2
  export DS TL_FRONT_DISK3=$bundle CPUS=0-7 MEM_CAP=${MEM_CAP:-24G} COLD=1 DURATION=${DURATION:-60} PROFILE=0 PHASES=${PHASES:-cold}
  export TXGEN_PIPES=${TXGEN_PIPES:-4} TXGEN_CPUS=${TXGEN_CPUS:-8-23}
  # the datadir v2 import every run copies (stage100.sh's tempolang@disk3)
  imp3="$SD/dd/tempolang@disk3-$DS"
  [ -n "$(ls -A "$imp3" 2> /dev/null)" ] || { rm -rf "$imp3"; GROUP=imp-d3 AXES=import sh scripts/storage/stage100.sh import tempolang@disk3; }
  [ -n "$(ls -A "$imp3" 2> /dev/null)" ] || { echo "xe_box: disk3 import of $DS failed ($imp3 is empty)" >&2; exit 1; }
  # the verifier's state: the same dataset imported for the full validator
  # (a v0 datadir: tempolang@mem with the full bundle), made once
  full=${VERIFY_BUNDLE:-$SD/bundle-verify-full}
  if [ "${VERIFY:-1}" != 0 ]; then
    [ -x "$full" ] || STATE_FILES=full sh scripts/harness/pack.sh "$full" > "$SD/results/$tag.verify.pack" 2>&1 ||
      { echo "xe_box: d3run $tag: packing the full bundle failed ($SD/results/$tag.verify.pack)" >&2; exit 1; }
    impm="$SD/dd/tempolang@mem-$DS"
    [ -n "$(ls -A "$impm" 2> /dev/null)" ] || { rm -rf "$impm"; TL_FRONT_MEM=$full GROUP=imp-mem AXES=import sh scripts/storage/stage100.sh import tempolang@mem; }
  fi
  rm -f "$SD/results/$tag.store"
  env "$@" LOAD_STORE="$SD/results/$tag.store" TPS=${TPS:-150000} TXGEN_SEND_ARGS="${TXGEN_SEND_ARGS:---max-pending 0}" GROUP=$tag sh scripts/storage/stage100.sh load tempolang@disk3 || echo "xe_box: d3run $tag failed" >&2
  ls -t "$SD"/logs/load-tempolang-$DS-*.log | head -1 > "$SD/results/$tag.logname"
  [ "${VERIFY:-1}" = 0 ] || VERIFY_BUNDLE=$full bash "$0" verify "$tag" ;;
verify)
  tag=${1:?verify TAG}
  st=$SD/results/$tag.store
  [ -s "$st" ] || { echo "xe_box: verify $tag: no block store ($st: load.sh's LOAD_STORE)" >&2; exit 1; }
  full=${VERIFY_BUNDLE:-$SD/bundle-verify-full}
  [ -x "$full" ] || STATE_FILES=full sh scripts/harness/pack.sh "$full" > "$SD/results/$tag.verify.pack" 2>&1 ||
    { echo "xe_box: verify $tag: packing the full bundle failed ($SD/results/$tag.verify.pack)" >&2; exit 1; }
  # the run's last finalized block (its node log's F lines)
  log=$(cat "$SD/results/$tag.logname" 2> /dev/null)
  read -r n h < <(awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) { n = substr($i, 3) + 0; if (n >= m) { m = n; d = $3 } } } END { print m + 0, d }' "$log" 2> /dev/null)
  [ "${n:-0}" -gt 0 ] || { echo "xe_box: verify $tag: no finalized block in the node log (${log:-none})" >&2; exit 1; }
  # the state the load's node started on: the imported datadir, regenesised
  # onto the dataset's lone devnet (scripts/storage/load.sh)
  imp=$SD/dd/tempolang@mem-$DS; nd=$SD/$DS/node-devnet; vd=$SD/dd/verify-$tag; vo=$SD/results/$tag.verify
  # VERIFY_STATE=disk3: the replaying validator is disk3's own (VERIFY_BUNDLE
  # a disk3 bundle, default $SD/bundle/tl-disk3) on a copy of the run's
  # datadir v2 import: a disk3 run's block 0 is built on that import, whose
  # regenesis (--sync-validator-config-v2) gives another state root than the
  # v0 import's on the bloat datasets, so a full validator cannot take its
  # chain; it re-executes every block through disk3's import path (not x3)
  if [ "${VERIFY_STATE:-full}" = disk3 ]; then
    imp=$SD/dd/tempolang@disk3-$DS; full=${VERIFY_BUNDLE:-$SD/bundle/tl-disk3}
  fi
  [ -n "$(ls -A "$imp" 2> /dev/null)" ] || { echo "xe_box: verify $tag: no imported datadir $imp" >&2; exit 1; }
  rm -rf "$vd"; cp -a "$imp" "$vd"
  "$full" regenesis --chain "$nd/genesis.json" --datadir "$vd" --sync-validator-config-v2 > "$vo.regenesis" 2>&1 ||
    { echo "xe_box: verify $tag: regenesis failed ($vo.regenesis)" >&2; rm -rf "$vd"; exit 1; }
  # the harness's node input for that datadir (tempo node --tl.dry-run; no
  # RPC) and its validator, following only (no share), on a copy of the
  # run's block store: it replays every stored block from the genesis, each
  # executed and its roots checked (node/val_glue.tl vg_store_replay; the
  # blocks are read one at a time, whatever the store's size: a node input
  # holds at most IN_CAP, 256 MiB, of them)
  "$full" node --datadir "$vd" --chain "$nd/genesis.json" --consensus.signing-key "$nd/127.0.0.1:8000/signing.key" \
    --consensus.listen-address 127.0.0.1:${VERIFY_PORT:-18990} --tl.dry-run > "$vo.dry" 2> "$vo.dryerr" || { echo "xe_box: verify $tag: dry run failed ($vo.dryerr)" >&2; exit 1; }
  in=$(sed -n 's/.*node input \([^ ]*\) (.*/\1/p' "$vo.dryerr" | head -1)
  read -r bin port _ _ g _ < "$vo.dry"
  sk=$(tr -d ' \n\r' < "$nd/127.0.0.1:8000/signing.key"); sk=${sk#0x}
  [ -s "$in" ] && [ -x "$bin" ] || { echo "xe_box: verify $tag: no node input or validator from the dry run ($vo.dry)" >&2; exit 1; }
  rm -rf "$vo.vs"; mkdir -p "$vo.vs"; cp "$st" "$vo.vs/journal.blocks"
  t0=$(date +%s)
  grep -v '^H ' "$in" > "$vo.in"
  "$bin" "$port" "$sk" - "$g" 60 "$vo.vs/journal" < "$vo.in" > "$vo.out" 2> "$vo.err" & p=$!
  # until it caught up (the replay's end) or exited, VERIFY_TIMEOUT (7200) s at most
  end=$(( $(date +%s) + ${VERIFY_TIMEOUT:-7200} ))
  while ! grep -q '^node: caught up to ' "$vo.out" && kill -0 $p 2> /dev/null && [ "$(date +%s)" -lt $end ]; do sleep 1; done
  kill -9 $p 2> /dev/null; wait $p 2> /dev/null
  rm -rf "$vd" "$vo.vs"
  m=$(sed -n 's/^node: caught up to \([0-9]*\) .*/\1/p' "$vo.out" | tail -n 1)
  mh=$(sed -n 's/^node: caught up to [0-9]* \([0-9a-f]*\).*/\1/p' "$vo.out" | tail -n 1)
  stop=$(sed -n 's/^node: block store replay stopped at \([0-9]*\) code \([0-9]*\).*/\1 \2/p' "$vo.out" | head -n 1)
  die=$(sed -n 's/^sx_validator: fail \([0-9]*\).*/\1/p' "$vo.err" | tail -n 1)
  bad=0; code=0; why=
  if [ -n "$m" ] && [ "$m" -ge "$n" ] && [ -z "$stop" ] && grep -q "^node: from the block store $m blocks 1\.\.$m\$" "$vo.out" &&
     { [ "$m" != "$n" ] || [ "$mh" = "${h#0x}" ]; }; then
    ok=1; echo "xe_box: verify $tag: replayed blocks 1..$m (the run finalized $n), every root checked: all_ok ($(( $(date +%s) - t0 )) s)"
  else
    ok=0
    if [ -n "$stop" ]; then bad=${stop% *}; code=${stop#* }
      ! grep -q '^node: block store replay stopped at .* unkept' "$vo.out" || why="its parent is not the replayed chain's tip (another genesis or state)"
    elif [ -n "$die" ]; then bad=$(( ${m:-0} + 1 )); code=$die
    else bad=$(( ${m:-0} + 1 )); why="the block store ends or does not read there"; fi
    echo "xe_box: verify $tag: FAIL: the replay of 1..$n stopped at block $bad (code $code$([ -n "$die" ] && echo ", validator exit $die")${why:+, $why}; caught up to ${m:-none}): $vo.out $vo.err"
  fi
  printf '{"metric":"import_ok","value":%s}\n{"metric":"import_first_bad","value":%s}\n{"metric":"import_code","value":%s}\n{"metric":"import_blocks","value":%s}\n' "$ok" "$bad" "$code" "${m:-0}" >> "$SD/results/$tag.jsonl"
  [ "$ok" = 1 ] ;;
show)
  for t in "$@"; do
    printf '%s' "$t"
    for m in tps block_p50_ms block_p99_ms blocks import_ok import_first_bad fw_private_dirty_max_kb; do
      printf ' %s=%s' $m "$(grep -ho "\"metric\":\"$m\",\"value\":[0-9.]*" "$SD/results/$t.jsonl" 2> /dev/null | head -1 | sed 's/.*://')"
    done
    awk '$2 ~ /^load\.(oom|peak_rss_bytes|cgroup_peak_bytes)$/ { printf " %s=%s", substr($2, 6), $5 }' $SD/results/$t.load.tempolang@*.out 2> /dev/null
    echo
  done ;;
*) echo "xe_box.sh: unknown command $cmd" >&2; exit 2 ;;
esac

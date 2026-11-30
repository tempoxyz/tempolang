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
#   sudo -E bash scripts/engine/xe_box.sh run-rust TAG [VAR=value ...]
#                                                          the same load on Rust tempo ($SD/bin/tempo-reth,
#                                                          reth's import of DS), same env and defaults; no
#                                                          verify (it is the reference)
#   bash scripts/engine/xe_box.sh show TAG...              tps, block p50/p99, CPU per tx, oom, peak memory,
#                                                          import; fails on a TAG with a metric twice
# A TAG that has results ($SD/results/TAG.*) is refused: FORCE=1 deletes them
# (and the GROUP's .done list stage100.sh skips by) first.
#   sudo -E bash scripts/engine/xe_box.sh d3run TAG BUNDLE [VAR=value ...]
#                                                          the same over disk3 (tempolang@disk3, BUNDLE a
#                                                          v2 bundle: disk3's or xe over disk3's,
#                                                          scripts/harness/pack.sh) on DS's datadir v2
#                                                          import, then verify as run does (the full
#                                                          validator starts from a tempolang@mem import
#                                                          of the same dataset, made once)
#   sudo -E bash scripts/engine/xe_box.sh verify TAG       the run's block store (kept by load.sh's
#                                                          LOAD_STORE) replayed by a STATE_FILES=full
#                                                          validator without r3 from the same datadir,
#                                                          every block executed and its roots checked,
#                                                          then every replayed block's hash and
#                                                          transaction count checked against the
#                                                          node's chain over RPC (TAG.chain, load.sh's
#                                                          LOAD_CHAIN) and the blocks load_sum.py
#                                                          counted (xe_chain_check.py): all_ok, or the
#                                                          first bad block and its code; run does it
#                                                          after each load
# env, the same for every arm (run, run-rust, d3run; VAR=value arguments of
# these names count as env): SD (/data/storage), DS (bloat1gf), TPS (150000),
# DURATION (60), PHASES (cold), COLD (1), CPUS (0-7: the node's), MEM_CAP (24G:
# the scoreboard's; a larger cap is a diagnostic row), REF_BUDGET (1: the
# reference harness's node budget instead, tempo's bench-e2e.nu E2E_A_CPUS and
# E2E_A_MEMORY: CPUS=REF_CPUS (0-7,16-23) and MEM_CAP=REF_MEM_CAP (60G)),
# TXGEN_CPUS (default: the online CPUs outside CPUS and their cores' SMT
# siblings), TXGEN_PIPES (default: one per TXGEN_PIPE_CPUS (8) of TXGEN_CPUS,
# load.sh's ~40-55k tx/s a pipeline on 8 cores; at least 1), TXGEN_WORKERS
# (default: load.sh's, one per CPU of a pipeline's share), TXGEN_SEND_ARGS
# (--max-pending 0); TAG.env records what a run used. VERIFY (1: run verifies
# its load's chain; 0 skips), VERIFY_BUNDLE (the verifier; default a
# STATE_FILES=full FULL_R3=0 bundle of this checkout, packed once per commit
# into $SD/bundle-verify-full-<commit>, so its roots never go through the r3
# engine the xe node roots with), VERIFY_ENV (VAR=value words for the
# verifier, which runs under env -i with PATH, HOME and TL_FULL_R3=0 only, so
# the caller's environment, sudo -E's, never reaches it).
# run's results: $SD/results/TAG.jsonl and TAG.load.tempolang@mem.out, the
# psamp snapshots ($SD/results/TAG.tree.jsonl, for loadprof/breakdown.py), the
# node's chain over RPC (TAG.chain: xe_chain.sh's lines, no raw blocks) and
# the node log's path in $SD/results/TAG.logname. TAG.jsonl's import_ok row
# names the verifier: its version (commit), sha256, whether its ELF links r3
# and its environment.
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R" || exit 1
export SD=${SD:-/data/storage}
DS=${DS:-bloat1gf}
cmd=${1:?usage: xe_box.sh setup|gate|pack|run|run-rust|d3run|show|verify}; shift
# the verifier's bundle (VERIFY_BUNDLE, or this checkout's STATE_FILES=full
# FULL_R3=0 bundle: store/state_r3_none.tl, no r3 code linked), packed when
# absent: keyed by the commit and, in a tree with changes, their sha256, so a
# bundle of another commit is never reused. vbundle <pack log>
vbundle() {
  [ -z "${VERIFY_BUNDLE:-}" ] || { echo "$VERIFY_BUNDLE"; return 0; }
  _k=$(git rev-parse --short=12 HEAD) || return 1
  [ -z "$(git status --porcelain --untracked-files=no)" ] || _k=$_k-dirty-$(git diff HEAD | sha256sum | cut -c1-12)
  _f=$SD/bundle-verify-full-$_k
  [ -x "$_f" ] || FULL_R3=0 STATE_FILES=full sh scripts/harness/pack.sh "$_f" > "$1" 2>&1 || return 1
  echo "$_f"
}
# a file of a bundle's payload (scripts/harness/pack.sh: a tar.gz after the stub)
vb_file() { # bundle path
  _o=$(sed -n '1,12s/^id=[0-9a-f]* off=\([0-9]*\)$/\1/p' "$1" | head -n 1)
  [ -n "$_o" ] && tail -c +"$_o" "$1" | tar -xzOf - "./$2" 2> /dev/null
}
# 1 when a bundle's validator links r3 (store/state_r3.tl reads TL_FULL_R3=)
vb_r3() { if vb_file "$1" bin/sx_validator_full | grep -aqF 'TL_FULL_R3='; then echo 1; else echo 0; fi; }
# the verifier's commands: under env -i with PATH, HOME, TL_FULL_R3=0 and VERIFY_ENV
venv() {
  # shellcheck disable=SC2086 # VERIFY_ENV: VAR=value words
  env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME="${HOME:-/root}" TL_FULL_R3=0 ${VERIFY_ENV:-} "$@"
}
# a taskset list's CPUs, one per line (cpus_list 0-3,8 -> 0 1 2 3 8)
cpus_list() { echo "$1" | tr ',' '\n' | awk -F- 'NF { for (c = $1; c <= ($2 == "" ? $1 : $2); c++) print c }'; }
# the online CPUs outside a taskset list and its cores' SMT siblings, as a list
cpus_off() {
  _x=$(for c in $(cpus_list "$1"); do cat "/sys/devices/system/cpu/cpu$c/topology/thread_siblings_list" 2> /dev/null || echo "$c"; done | tr '\n' ',')
  cpus_list "$(cat /sys/devices/system/cpu/online)" | grep -vxF -f <(cpus_list "$_x"; cpus_list "$1") |
    awk 'NR == 1 { a = b = $1; next } $1 == b + 1 { b = $1; next } { printf "%s%s,", a, (a == b ? "" : "-" b); a = b = $1 } END { if (NR) printf "%s%s\n", a, (a == b ? "" : "-" b) }'
}
# the load's settings, every arm alike (header): VAR=value arguments of the
# harness's own names exported first; then TAG.env says what the run used
arm_env() { # tag args...
  _t=$1; shift
  for _a; do case $_a in CPUS=* | MEM_CAP=* | REF_BUDGET=* | REF_CPUS=* | REF_MEM_CAP=* | TPS=* | DURATION=* | PHASES=* | COLD=* | TXGEN_*=*) export "${_a?}" ;; esac; done
  if [ "${REF_BUDGET:-0}" = 1 ]; then CPUS=${REF_CPUS:-0-7,16-23}; MEM_CAP=${REF_MEM_CAP:-60G}; fi
  CPUS=${CPUS:-0-7}; MEM_CAP=${MEM_CAP:-24G}
  TXGEN_CPUS=${TXGEN_CPUS:-$(cpus_off "$CPUS")}
  [ -n "$TXGEN_CPUS" ] || { echo "xe_box: $_t: no CPU left for txgen outside CPUS=$CPUS and its SMT siblings: set TXGEN_CPUS" >&2; exit 1; }
  _n=$(cpus_list "$TXGEN_CPUS" | wc -l); _pc=${TXGEN_PIPE_CPUS:-8}
  TXGEN_PIPES=${TXGEN_PIPES:-$(( _n / _pc > 0 ? _n / _pc : 1 ))}
  export DS CPUS MEM_CAP TXGEN_CPUS TXGEN_PIPES COLD=${COLD:-1} DURATION=${DURATION:-60} PHASES=${PHASES:-cold} TPS=${TPS:-150000} PROFILE=${PROFILE:-0}
  export TXGEN_SEND_ARGS=${TXGEN_SEND_ARGS:---max-pending 0}
  mkdir -p "$SD/results"
  echo "DS=$DS CPUS=$CPUS MEM_CAP=$MEM_CAP REF_BUDGET=${REF_BUDGET:-0} TPS=$TPS DURATION=$DURATION PHASES=$PHASES COLD=$COLD TXGEN_CPUS=$TXGEN_CPUS TXGEN_PIPES=$TXGEN_PIPES TXGEN_WORKERS=${TXGEN_WORKERS:-} TXGEN_SEND_ARGS=$TXGEN_SEND_ARGS" > "$SD/results/$_t.env"
  echo "xe_box: $_t: $(cat "$SD/results/$_t.env")" >&2
}
# a TAG's results must not exist (a rerun appended to them, and stage100.sh's
# GROUP .done list skipped its load): refused, or deleted with FORCE=1
tag_fresh() { # tag
  case $1 in '' | *[!A-Za-z0-9._@+-]*) echo "xe_box: TAG $1: letters, digits and ._@+- only" >&2; exit 2 ;; esac
  _old=$(ls -d "$SD/results/$1".* 2> /dev/null)
  [ -n "$_old" ] || return 0
  [ "${FORCE:-0}" = 1 ] || { echo "xe_box: TAG $1 has results ($(echo "$_old" | wc -l) files: $SD/results/$1.*): another TAG, or FORCE=1 to delete them" >&2; exit 1; }
  echo "xe_box: FORCE=1: deleting $SD/results/$1.* (with its .done list)" >&2
  rm -rf "$SD/results/$1".*
}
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
run | run-rust)
  if [ "$cmd" = run ]; then
    tag=${1:?run TAG BUNDLE}; bundle=${2:?run TAG BUNDLE}; shift 2; impl=tempolang@mem; gi="imp-mem"
    export TL_FRONT_MEM=$bundle
  else
    tag=${1:?run-rust TAG}; shift; impl=reth; gi="imp-reth"
  fi
  tag_fresh "$tag"; arm_env "$tag" "$@"
  # the imported datadir every run copies; a failed import can leave it empty
  imp="$SD/dd/$impl-$DS"
  [ -n "$(ls -A "$imp" 2> /dev/null)" ] || { rm -rf "$imp"; GROUP=$gi AXES=import sh scripts/storage/stage100.sh import "$impl"; }
  [ -n "$(ls -A "$imp" 2> /dev/null)" ] || { echo "xe_box: $impl import of $DS failed ($imp is empty)" >&2; exit 1; }
  sp=; [ "$impl" = reth ] || { python3 scripts/engine/loadprof/psamp.py "$SD/results/$tag" 900 0.01 & sp=$!; }
  # tempolang: its block store and its chain over RPC (hashes and
  # transaction counts, no raw blocks) for verify
  la=(); [ "$impl" = reth ] || la=(LOAD_STORE="$SD/results/$tag.store" LOAD_CHAIN="$SD/results/$tag.chain" XE_CHAIN_RAW=0)
  env "$@" "${la[@]}" LOAD_LOGFILE="$SD/results/$tag.logname" GROUP="$tag" sh scripts/storage/stage100.sh load "$impl" || echo "xe_box: load $tag failed" >&2
  [ -z "$sp" ] || { kill "$sp"; wait "$sp" 2> /dev/null; }
  # every xe row carries its chain's import by a full validator
  [ "$impl" = reth ] || [ "${VERIFY:-1}" = 0 ] || bash "$0" verify "$tag" ;;
d3run)
  tag=${1:?d3run TAG BUNDLE}; bundle=${2:?d3run TAG BUNDLE}; shift 2
  export TL_FRONT_DISK3=$bundle
  tag_fresh "$tag"; arm_env "$tag" "$@"
  # the datadir v2 import every run copies (stage100.sh's tempolang@disk3)
  imp3="$SD/dd/tempolang@disk3-$DS"
  [ -n "$(ls -A "$imp3" 2> /dev/null)" ] || { rm -rf "$imp3"; GROUP=imp-d3 AXES=import sh scripts/storage/stage100.sh import tempolang@disk3; }
  [ -n "$(ls -A "$imp3" 2> /dev/null)" ] || { echo "xe_box: disk3 import of $DS failed ($imp3 is empty)" >&2; exit 1; }
  # the verifier's state: the same dataset imported for the full validator
  # (a v0 datadir: tempolang@mem with the verifier's bundle), made once
  if [ "${VERIFY:-1}" != 0 ]; then
    full=$(vbundle "$SD/results/$tag.verify.pack") ||
      { echo "xe_box: d3run $tag: packing the verifier failed ($SD/results/$tag.verify.pack)" >&2; exit 1; }
    impm="$SD/dd/tempolang@mem-$DS"
    [ -n "$(ls -A "$impm" 2> /dev/null)" ] || { rm -rf "$impm"; TL_FRONT_MEM=$full GROUP=imp-mem AXES=import sh scripts/storage/stage100.sh import tempolang@mem; }
  fi
  env "$@" LOAD_STORE="$SD/results/$tag.store" LOAD_CHAIN="$SD/results/$tag.chain" XE_CHAIN_RAW=0 LOAD_LOGFILE="$SD/results/$tag.logname" GROUP="$tag" sh scripts/storage/stage100.sh load tempolang@disk3 || echo "xe_box: d3run $tag failed" >&2
  [ "${VERIFY:-1}" = 0 ] || VERIFY_BUNDLE=$full bash "$0" verify "$tag" ;;
verify)
  tag=${1:?verify TAG}
  st=$SD/results/$tag.store
  [ -s "$st" ] || { echo "xe_box: verify $tag: no block store ($st: load.sh's LOAD_STORE)" >&2; exit 1; }
  vo=$SD/results/$tag.verify
  # the run's last finalized block (its node log's F lines)
  log=$(cat "$SD/results/$tag.logname" 2> /dev/null)
  read -r n h < <(awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) { n = substr($i, 3) + 0; if (n >= m) { m = n; d = $3 } } } END { print m + 0, d }' "$log" 2> /dev/null)
  [ "${n:-0}" -gt 0 ] || { echo "xe_box: verify $tag: no finalized block in the node log (${log:-none})" >&2; exit 1; }
  # the state the load's node started on: the imported datadir, regenesised
  # onto the dataset's lone devnet (scripts/storage/load.sh)
  imp=$SD/dd/tempolang@mem-$DS; nd=$SD/$DS/node-devnet; vd=$SD/dd/verify-$tag
  # VERIFY_STATE=disk3: the replaying validator is disk3's own (VERIFY_BUNDLE
  # a disk3 bundle, default $SD/bundle/tl-disk3) on a copy of the run's
  # datadir v2 import: a disk3 run's block 0 is built on that import, whose
  # regenesis (--sync-validator-config-v2) gives another state root than the
  # v0 import's on the bloat datasets, so a full validator cannot take its
  # chain; it re-executes every block through disk3's import path (not x3)
  if [ "${VERIFY_STATE:-full}" = disk3 ]; then
    imp=$SD/dd/tempolang@disk3-$DS; full=${VERIFY_BUNDLE:-$SD/bundle/tl-disk3}
  else
    full=$(vbundle "$vo.pack") || { echo "xe_box: verify $tag: packing the verifier failed ($vo.pack)" >&2; exit 1; }
  fi
  [ -x "$full" ] || { echo "xe_box: verify $tag: no verifier bundle $full" >&2; exit 1; }
  # the verifier, recorded with import_ok: its version (the commit it was
  # packed at), sha256, whether its ELF links r3 (a full verifier must not)
  vver=$(vb_file "$full" VERSION | head -n 1); vsha=$(sha256sum "$full" | cut -d' ' -f1); vr3=$(vb_r3 "$full")
  [ "$vr3" = 0 ] || [ "${VERIFY_STATE:-full}" = disk3 ] ||
    echo "xe_box: verify $tag: the verifier $full links r3 (it runs with TL_FULL_R3=0; FULL_R3=0 bundles do not link it)" >&2
  [ -n "$(ls -A "$imp" 2> /dev/null)" ] || { echo "xe_box: verify $tag: no imported datadir $imp" >&2; exit 1; }
  rm -rf "$vd"; cp -a "$imp" "$vd"
  venv "$full" regenesis --chain "$nd/genesis.json" --datadir "$vd" --sync-validator-config-v2 > "$vo.regenesis" 2>&1 ||
    { echo "xe_box: verify $tag: regenesis failed ($vo.regenesis)" >&2; rm -rf "$vd"; exit 1; }
  # the harness's node input for that datadir (tempo node --tl.dry-run; no
  # RPC) and its validator, following only (no share), on a copy of the
  # run's block store: it replays every stored block from the genesis, each
  # executed and its roots checked (node/val_glue.tl vg_store_replay; the
  # blocks are read one at a time, whatever the store's size: a node input
  # holds at most IN_CAP, 256 MiB, of them)
  venv "$full" node --datadir "$vd" --chain "$nd/genesis.json" --consensus.signing-key "$nd/127.0.0.1:8000/signing.key" \
    --consensus.listen-address 127.0.0.1:${VERIFY_PORT:-18990} --tl.dry-run > "$vo.dry" 2> "$vo.dryerr" || { echo "xe_box: verify $tag: dry run failed ($vo.dryerr)" >&2; exit 1; }
  in=$(sed -n 's/.*node input \([^ ]*\) (.*/\1/p' "$vo.dryerr" | head -1)
  read -r bin port _ _ g _ < "$vo.dry"
  sk=$(tr -d ' \n\r' < "$nd/127.0.0.1:8000/signing.key"); sk=${sk#0x}
  [ -s "$in" ] && [ -x "$bin" ] || { echo "xe_box: verify $tag: no node input or validator from the dry run ($vo.dry)" >&2; exit 1; }
  rm -rf "$vo.vs"; mkdir -p "$vo.vs"; cp "$st" "$vo.vs/journal.blocks"
  t0=$(date +%s)
  grep -v '^H ' "$in" > "$vo.in"
  venv "$bin" "$port" "$sk" - "$g" 60 "$vo.vs/journal" < "$vo.in" > "$vo.out" 2> "$vo.err" & p=$!
  # until it caught up (the replay's end) or exited, VERIFY_TIMEOUT (7200) s at most
  end=$(( $(date +%s) + ${VERIFY_TIMEOUT:-7200} ))
  while ! grep -q '^node: caught up to ' "$vo.out" && kill -0 $p 2> /dev/null && [ "$(date +%s)" -lt $end ]; do sleep 1; done
  kill -9 $p 2> /dev/null; wait $p 2> /dev/null
  rm -rf "$vd" "$vo.vs"
  m=$(sed -n 's/^node: caught up to \([0-9]*\) .*/\1/p' "$vo.out" | tail -n 1)
  mh=$(sed -n 's/^node: caught up to [0-9]* \([0-9a-f]*\).*/\1/p' "$vo.out" | tail -n 1)
  stop=$(sed -n 's/^node: block store replay stopped at \([0-9]*\) code \([0-9]*\).*/\1 \2/p' "$vo.out" | head -n 1)
  die=$(sed -n 's/^sx_validator: fail \([0-9]*\).*/\1/p' "$vo.err" | tail -n 1)
  ok=0; bad=0; code=0; why=
  if [ -n "$m" ] && [ "$m" -ge "$n" ] && [ -z "$stop" ] && grep -q "^node: from the block store $m blocks 1\.\.$m\$" "$vo.out" &&
     { [ "$m" != "$n" ] || [ "$mh" = "${h#0x}" ]; }; then
    ok=1
  fi
  # every replayed block against the node's chain over RPC (TAG.chain) and the
  # blocks load_sum.py counted (the run's blocks-<phase>.jsonl), and the run's
  # last finalized block against the replayed one at its height
  cok=; crows=0; clines=0; cbad=
  if [ "$ok" = 1 ]; then
    ca=(); [ ! -s "$SD/results/$tag.chain" ] || ca=(--chain "$SD/results/$tag.chain")
    [ ${#ca[@]} -gt 0 ] || echo "xe_box: verify $tag: no chain over RPC ($SD/results/$tag.chain, load.sh's LOAD_CHAIN): only load_sum's blocks checked" >&2
    rows=(); for f in "$log".d/blocks-*.jsonl; do [ ! -f "$f" ] || rows+=("$f"); done
    python3 -I scripts/engine/xe_chain_check.py "$st" "$m" "${ca[@]}" --fin "$n" "$h" "${rows[@]}" > "$vo.chain" 2>&1
    cok=$(sed -n 's/^chain_ok //p' "$vo.chain"); crows=$(sed -n 's/^chain_rows //p' "$vo.chain"); clines=$(sed -n 's/^chain_lines //p' "$vo.chain")
    cbad=$(sed -n 's/^chain_bad //p' "$vo.chain")
    [ "$cok" = 1 ] || ok=0
  fi
  if [ "$ok" = 1 ]; then
    echo "xe_box: verify $tag: replayed blocks 1..$m (the run finalized $n), every root checked, hashes and transaction counts match $clines blocks over RPC and $crows counted by load_sum: all_ok ($(( $(date +%s) - t0 )) s; verifier $vver r3 $vr3)"
  elif [ -n "$cbad" ]; then
    bad=${cbad%% *}; code=0
    echo "xe_box: verify $tag: FAIL: replayed blocks 1..$m, but block $bad does not match what the run measured (${cbad#* }): $vo.chain"
  else
    ok=0
    if [ -n "$stop" ]; then bad=${stop% *}; code=${stop#* }
      ! grep -q '^node: block store replay stopped at .* unkept' "$vo.out" || why="its parent is not the replayed chain's tip (another genesis or state)"
    elif [ -n "$die" ]; then bad=$(( ${m:-0} + 1 )); code=$die
    else bad=$(( ${m:-0} + 1 )); why="the block store ends or does not read there"; fi
    echo "xe_box: verify $tag: FAIL: the replay of 1..$n stopped at block $bad (code $code$([ -n "$die" ] && echo ", validator exit $die")${why:+, $why}; caught up to ${m:-none}): $vo.out $vo.err"
  fi
  # a rerun of verify replaces the TAG's import rows
  sed -i '/"metric":"import_/d' "$SD/results/$tag.jsonl" 2> /dev/null || :
  printf '{"metric":"import_ok","value":%s,"verifier":"%s","verifier_sha256":"%s","verifier_r3":%s,"verifier_env":"TL_FULL_R3=0 %s"}\n' "$ok" "$vver" "$vsha" "$vr3" "${VERIFY_ENV:-}" >> "$SD/results/$tag.jsonl"
  printf '{"metric":"import_first_bad","value":%s}\n{"metric":"import_code","value":%s}\n{"metric":"import_blocks","value":%s}\n' "$bad" "$code" "${m:-0}" >> "$SD/results/$tag.jsonl"
  printf '{"metric":"import_chain_ok","value":%s}\n{"metric":"import_chain_lines","value":%s}\n{"metric":"import_chain_rows","value":%s}\n' "${cok:-null}" "${clines:-0}" "${crows:-0}" >> "$SD/results/$tag.jsonl"
  [ "$ok" = 1 ] ;;
show)
  st=0
  for t in "$@"; do
    # an axis's metric twice: a TAG run twice into one file (before tag_fresh)
    dup=$(awk -F'"' '{ a = ""; m = ""; for (i = 2; i < NF; i += 2) { if ($i == "axis") a = $(i + 2); if ($i == "metric") m = $(i + 2) }
      if (m != "") c[a "." m]++ } END { for (k in c) if (c[k] > 1) printf " %s(x%d)", k, c[k] }' "$SD/results/$t.jsonl" 2> /dev/null)
    [ -z "$dup" ] || { echo "xe_box: show $t: metrics more than once in $SD/results/$t.jsonl:$dup" >&2; st=1; continue; }
    printf '%s' "$t"
    for m in tps block_p50_ms block_p99_ms blocks cpu_us_tx cpu_cores import_ok import_first_bad; do
      printf ' %s=%s' $m "$(grep -ho "\"metric\":\"$m\",\"value\":[0-9.]*" "$SD/results/$t.jsonl" 2> /dev/null | head -1 | sed 's/.*://')"
    done
    awk '$2 ~ /^load\.(oom|peak_rss_bytes|cgroup_peak_bytes)$/ { printf " %s=%s", substr($2, 6), $5 }' "$SD/results/$t".load.*.out 2> /dev/null
    echo
  done
  exit $st ;;
*) echo "xe_box.sh: unknown command $cmd" >&2; exit 2 ;;
esac

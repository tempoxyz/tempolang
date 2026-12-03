#!/bin/bash
# mio_ab.sh: a bench-box A/B of datadir v2 merge switches over disk3 (store/v2_merge.tl, forked by the
# stager: docs/engine/disk3.md section 11) at 75 or 100 GiB, every run through scripts/engine/xe_box.sh
# d3run (the clock gate, the env metric, memory.events and INVALID marks of every row), interleaved
# round-robin, then the metrics a merge change moves (scripts/engine/mio_sum.py). Run from a checkout's
# root as root (sudo -E), on an m4-metal-large box (bare metal, two NVMe for /data).
#
#   sudo -E bash scripts/engine/mio_ab.sh all ARM...      setup, build, data, import, ab, sum (and verify
#                                                          with VERIFY_AFTER=1), each step timed into
#                                                          $SD/mio/steps
#   sudo -E bash scripts/engine/mio_ab.sh setup            governor, loopback NOTRACK, stage100 prep (packages,
#                                                          /data as md RAID0 over the free NVMe, ext4 noatime,
#                                                          the binaries; BIN_FROM a directory of tempo-xtask,
#                                                          txgen-tempo and bench skips their cargo builds),
#                                                          the host line ($SD/mio/host)
#   sudo -E bash scripts/engine/mio_ab.sh build ARM...     each arm's bundle: a worktree per ref at
#                                                          $SD/mio/wt/<sha12>, scripts/bootstrap.sh there,
#                                                          scripts/harness/pack.sh (d3: STATE_FILES=disk3,
#                                                          xd: STATE_FILES=xe XE_COLD=disk3, the bundles
#                                                          xe_box.sh d3run takes), BUILD_JOBS (4) at once
#   sudo -E bash scripts/engine/mio_ab.sh data             the dataset (stage100.sh data: tempo-xtask
#                                                          generate-state-bloat at SIZE_MIB)
#   sudo -E bash scripts/engine/mio_ab.sh import ARM...    the datadir v2 import every run copies (IMPORT,
#                                                          below), made once
#   sudo -E bash scripts/engine/mio_ab.sh ab ARM...        N rounds (3), each running every arm once, round r
#                                                          starting at arm r (scripts/storage/run.sh's
#                                                          rotation), REST s (20) between runs
#   sudo -E bash scripts/engine/mio_ab.sh verify ARM...    per arm one short run on VDS (bloat1gf: Rust's
#                                                          import of the 75 GiB dump alone takes ~86 min) and
#                                                          Rust tempo's block-by-block replay of its chain
#                                                          (xe_box.sh verify with VERIFY_TL=0: rust_replay.sh,
#                                                          then the chain check); best on a second box
#   bash scripts/engine/mio_ab.sh sum [RUNID]              mio_sum.py over a run's rows (default the last),
#                                                          also in $SD/results/RUNID.sum.txt and .sum.json
#   bash scripts/engine/mio_ab.sh collect [RUNID]          the run's text results in $SD/mio/RUNID-results.tgz
#   sudo -E bash scripts/engine/mio_ab.sh dry ARM...       the whole flow on a small host: DATA_DEVS=none,
#                                                          a 256 MiB dataset, CPUS=0-1, TXGEN_CPUS=2-3, one pipe,
#                                                          2,000 tx/s, 20 s phases, N=1, GATE_MIN=0, then verify
#                                                          on the same dataset and sum: proves the scripts, not a
#                                                          measurement
#
# ARM: one argument, "LABEL:REF[:KIND] [VAR=value ...]": LABEL letters, digits, _ and -; REF what git
# rev-parse takes (a commit, origin/<branch> in a clone of the shipped bundle); KIND d3 (the disk3
# bundle, default) or xd (xe over disk3); the VAR=value words the arm's node environment (no spaces in
# a value), after TL_D3X_LOG=1, so an arm may override it. Up to four refs; one ref with different env
# arms A/Bs switches on one build. One word is the driver's, not the node's: RA_KB=n (KiB, 0..65536)
# sets the readahead of the data device under $SD (the md array) and of each of its members (the NVMe,
# /sys/block/<md>/slaves) to n KiB (blockdev --setra, 2n sectors) before each of that arm's runs and
# puts every device's own value back after it (on INT or TERM too); TAG.ra records the values before,
# during and after, and the runs list the arm's ra_kb (default for arms without the word). A step given ARM arguments keeps them ($SD/mio/arms); a later step
# without any uses those.
#   sudo -E bash scripts/engine/mio_ab.sh all 'off:origin/main' 'join:origin/main TL_V2_JOIN=1' \
#       'rdch:origin/main TL_V2_RDCH=1'
#   sudo -E bash scripts/engine/mio_ab.sh all 'off:origin/main' 'fadv:origin/main TL_V2_FADV=1' \
#       'ra128:origin/main RA_KB=128'
#
# Env (each a default every arm shares; xe_box.sh's arm_env reads the harness names): SIZE (75: DS
# bloat75gf, SIZE_MIB 76800; 100: bloat100gf, 102400; 10: bloat10gf, 10240; 1: bloat1gf, 1024), DS and
# SIZE_MIB (override SIZE's), BLOAT_BALANCE (16777215), SD (/data/storage), N (3), REST (20), CPUS (0-7),
# MEM_CAP (24G), TPS (150000), DURATION (90), PHASES ("cold warm"), COLD (1), TXGEN_PIPES (4),
# TXGEN_CPUS (8-23), LOAD_ACCOUNTS (1250: 2 phases x 4 pipes x 1250 = the dump's 10,000 signable
# senders), TXGEN_SEND_ARGS (--max-pending 0), READY_TIMEOUT (3600), IMPORT (shared: one import by the
# first arm's ref's disk3 bundle, every run copying it; per-ref: one per ref, renamed into place
# before each run, for refs whose importer differs), RUNID (mio-<utc time>, kept in $SD/mio/runid for
# later steps; a new one each ab unless set), VDS (bloat1gf), VSIZE_MIB (1024), VDURATION (30, cold
# only), VTPS (TPS), VERIFY_ARMS (every arm's label), VERIFY_TL (0: Rust's replay alone; 1 adds
# tempolang's own, which needs VERIFY_STATE=disk3 VERIFY_SELF=1 on disk3 chains), GATE_MIN (3900),
# WORKLOAD (hot; disk: scripts/storage/load.sh's device load, docs/engine/disk_budget.md "Reproduce",
# which wants a dataset with SIGNABLE in the millions and TXGEN_PATCH), LOAD_DROP, LOAD_DROP_S and
# DISK_CEIL (load.sh's cache drop and the device's fio ceilings): when set, passed to every run as
# harness words (an arm's own VAR=value words come after, so WORKLOAD=disk or LOAD_DROP=0 in one arm
# overrides them; they are recorded in the row's env), SERVER_ID (the box's id as boxctl names it,
# recorded in the host line), GIT (git; /usr/bin/git on a
# boxctl box, where plain git is intercepted: a git wrapper first on PATH then runs it for every
# script here).
#
# Every run is one xe_box.sh d3run row, TAG <RUNID>-<LABEL>-r<round>, VERIFY=0, with beside it in
# $SD/results/mio (outside the TAG.* names xe_box.sh's tag_fresh refuses): TAG.ra (the data devices'
# readahead in 512-byte sectors, "ra_kb N|default set S before DEV=S... during DEV=S... after
# DEV=S..."), TAG.disk (the data device's
# /proc/diskstats sectors read and written, every 0.5 s, with the unix ms), TAG.dd0 and TAG.dd1 (the
# datadir's allocated and apparent bytes: the import it copied, and the run's copy after its phases,
# load.sh's LOAD_AFTER), TAG.log (d3run's output) and TAG.verify (xe_box.sh verify's). <RUNID>.runs lists the runs in order, <RUNID>.vruns the verify runs; mio_sum.py reads them.
# Why a copy per run: a merge rewrites the datadir in place (pages, index, free list), so every run
# must start from the same pristine import; load.sh copies it (cp -a, unmeasured: ext4 has no
# reflink, so a full copy of the ~48 GB datadir) and deletes the copy after, and no node opens the
# import itself.
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R" || exit 1
cmd=${1:-}; [ $# -eq 0 ] || shift
log() { echo "mio_ab $(date -u +%H:%M:%S): $*" >&2; }
die() { log "$*"; exit 1; }

if [ "$cmd" = dry ]; then
  # small-host defaults: every one still overridable
  export SD=${SD:-$HOME/mio-sd} DATA_DEVS=${DATA_DEVS:-none} DS=${DS:-bloatdry} SIZE_MIB=${SIZE_MIB:-256}
  export VDS=${VDS:-$DS} VSIZE_MIB=${VSIZE_MIB:-$SIZE_MIB} CPUS=${CPUS:-0-1} TXGEN_CPUS=${TXGEN_CPUS:-2-3}
  export TXGEN_PIPES=${TXGEN_PIPES:-1} TPS=${TPS:-2000} DURATION=${DURATION:-20} VDURATION=${VDURATION:-20}
  export LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-1000} N=${N:-1} REST=${REST:-2} GATE_MIN=${GATE_MIN:-0}
  export BUILD_JOBS=${BUILD_JOBS:-1} MEM_CAP=${MEM_CAP-}
fi
export SD=${SD:-/data/storage}
SIZE=${SIZE:-75}
case $SIZE in
75) ds0=bloat75gf; mib0=76800 ;;
100) ds0=bloat100gf; mib0=102400 ;;
10) ds0=bloat10gf; mib0=10240 ;;
1) ds0=bloat1gf; mib0=1024 ;;
*) die "SIZE is 75, 100, 10 or 1 (or set DS and SIZE_MIB)" ;;
esac
export DS=${DS:-$ds0} SIZE_MIB=${SIZE_MIB:-$mib0} BLOAT_BALANCE=${BLOAT_BALANCE:-16777215}
export N=${N:-3} REST=${REST:-20} CPUS=${CPUS:-0-7} MEM_CAP=${MEM_CAP-24G} TPS=${TPS:-150000}
export DURATION=${DURATION:-90} PHASES=${PHASES:-cold warm} COLD=${COLD:-1} TXGEN_PIPES=${TXGEN_PIPES:-4}
export TXGEN_CPUS=${TXGEN_CPUS:-8-23} LOAD_ACCOUNTS=${LOAD_ACCOUNTS:-1250} READY_TIMEOUT=${READY_TIMEOUT:-3600}
export TXGEN_SEND_ARGS=${TXGEN_SEND_ARGS:---max-pending 0} PROFILE=${PROFILE:-0} GATE_MIN=${GATE_MIN:-3900}
export VDS=${VDS:-bloat1gf} VSIZE_MIB=${VSIZE_MIB:-1024} VDURATION=${VDURATION:-30} VTPS=${VTPS:-$TPS}
IMPORT=${IMPORT:-shared}; BUILD_JOBS=${BUILD_JOBS:-4}
M=$SD/mio; RS=$SD/results; SX=$RS/mio
mkdir -p "$M" "$RS" "$SX" 2> /dev/null || die "cannot write $SD (run as root: sudo -E)"
# git: GIT names the real one; every script here (stage100.sh's clones, xe_box.sh's rev-parse) gets a
# wrapper first on PATH that runs it
GIT=${GIT:-git}
git_wrap() {
  [ "$GIT" != git ] || return 0
  mkdir -p "$M/gitbin"; printf '#!/bin/sh\nexec %s "$@"\n' "$GIT" > "$M/gitbin/git"; chmod +x "$M/gitbin/git"
}
if [ "$GIT" != git ]; then
  git_wrap; export PATH="$M/gitbin:$PATH"
fi
g() { "$GIT" -c safe.directory='*' -c advice.detachedHead=false "$@"; }

sha_of() { g rev-parse --verify -q "$1^{commit}"; }
# the arms: the arguments, else the ones a previous step kept; each arm's ref resolved to its commit
# when given ($M/arms.sha), so a branch that moves later does not change what the steps build and run
if [ $# -gt 0 ] && [ "$cmd" != sum ] && [ "$cmd" != collect ]; then
  printf '%s\n' "$@" > "$M/arms"; : > "$M/arms.sha"
  for a in "$@"; do
    l=${a%% *}; r=${l#*:}; r=${r%%:*}
    s=$(sha_of "$r") || die "arm '$a': no commit $r in $R"
    echo "${l%%:*} $s" >> "$M/arms.sha"
  done
fi
ARMS=(); [ ! -s "$M/arms" ] || mapfile -t ARMS < "$M/arms"
# parse_arm ARM: A_LABEL A_REF A_KIND A_ENV (the node's words) A_RAKB (RA_KB's KiB, empty without it)
parse_arm() {
  local first rest w env2=()
  first=${1%% *}; rest=; [ "$first" = "$1" ] || rest=${1#* }
  A_LABEL=${first%%:*}; w=${first#*:}; A_REF=${w%%:*}; A_KIND=d3; [ "$w" = "$A_REF" ] || A_KIND=${w#*:}
  [ "$w" != "$first" ] && [ -n "$A_REF" ] || die "arm '$1': LABEL:REF[:KIND] [VAR=value ...]"
  case $A_LABEL in '' | *[!A-Za-z0-9_-]*) die "arm '$1': its label is letters, digits, _ and - only" ;; esac
  case $A_KIND in d3 | xd) ;; *) die "arm '$1': kind $A_KIND is d3 or xd" ;; esac
  read -ra A_ENV <<< "$rest"
  A_RAKB=
  for w in "${A_ENV[@]}"; do
    [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*=.*$ ]] || die "arm '$1': '$w' is not VAR=value"
    case $w in
    RA_KB=*)
      A_RAKB=${w#RA_KB=}
      [[ $A_RAKB =~ ^[0-9]{1,5}$ ]] && [ "$A_RAKB" -le 65536 ] || die "arm '$1': RA_KB is a whole number of KiB, 0..65536"
      ;;
    *) env2+=("$w") ;;
    esac
  done
  A_ENV=(${env2[@]+"${env2[@]}"})
  A_SHA=$(awk -v l="$A_LABEL" '$1 == l { print $2; exit }' "$M/arms.sha" 2> /dev/null)
  [ -n "$A_SHA" ] || A_SHA=$(sha_of "$A_REF") || die "arm '$1': no commit $A_REF in $R"
}
need_arms() {
  [ ${#ARMS[@]} -gt 0 ] || die "$cmd: no arms (give LABEL:REF[:KIND] [VAR=value ...] arguments)"
  local a l refs=; local -A seen=()
  for a in "${ARMS[@]}"; do
    parse_arm "$a"; [ -z "${seen[$A_LABEL]:-}" ] || die "arm label $A_LABEL twice"; seen[$A_LABEL]=1
    l=$A_SHA
    case " $refs " in *" $l "*) ;; *) refs="$refs $l" ;; esac
  done
  [ "$(echo $refs | wc -w)" -le 4 ] || die "more than four refs"
}
s12() { echo "${1:0:12}"; }
bundle_of() { echo "$M/bundle/$(s12 "$1")-$2"; } # sha kind
# a bundle's "tempolang-bundle" stub line: KEY's value (xe_box.sh's bmeta)
bmeta() { head -c 4096 "$1" 2> /dev/null | sed -n "s/^# tempolang-bundle:.* $2=\([^ ]*\).*/\1/p" | head -1; }
step() { # name cmd...: timed into $M/steps
  local t0 st; t0=$(date +%s); log "step $1"
  "${@:2}"; st=$?
  echo "$1 $(( $(date +%s) - t0 )) s status $st $(date -u +%FT%TZ)" >> "$M/steps"
  log "step $1: $(( $(date +%s) - t0 )) s, status $st"
  return $st
}
# the block device (as /proc/diskstats names it) holding a path (lib.sh's sb_dev)
dev_of() {
  local mm; mm=$(findmnt -no MAJ:MIN -T "$1" 2> /dev/null | head -n 1 | tr -d ' ')
  [ -n "$mm" ] && [ -r "/sys/dev/block/$mm/uevent" ] || return 0
  sed -n 's/^DEVNAME=//p' "/sys/dev/block/$mm/uevent"
}
# RA_KB arms: the data device under $SD and, for an md array, its members (names under /dev)
ra_devs() {
  local d; d=$(dev_of "$SD"); [ -n "$d" ] || return 0
  echo "$d"
  [ ! -d "/sys/block/$d/slaves" ] || ls "/sys/block/$d/slaves"
}
ra_get() { # "DEV=sectors ..." for every ra_devs device
  local d v out=
  for d in $(ra_devs); do v=$(blockdev --getra "/dev/$d" 2> /dev/null) || v=none; out="$out $d=$v"; done
  echo "${out# }"
}
ra_set() { # sectors: on every ra_devs device
  local d st=0
  for d in $(ra_devs); do blockdev --setra "$1" "/dev/$d" || st=1; done
  return $st
}
RA_SAVED=
ra_restore() { # each device's sectors as ra_get printed them (RA_SAVED)
  local w v
  for w in $RA_SAVED; do
    v=${w#*=}; case $v in '' | *[!0-9]*) continue ;; esac
    blockdev --setra "$v" "/dev/${w%%=*}" || log "ra: cannot put /dev/${w%%=*} back to $v sectors"
  done
  RA_SAVED=
}
ddbytes() { # dir -> "alloc N apparent N"
  echo "alloc $(du -s -B1 "$1" 2> /dev/null | cut -f1) apparent $(du -s -B1 --apparent-size "$1" 2> /dev/null | cut -f1)"
}

do_setup() {
  for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do [ ! -w "$f" ] || echo performance > "$f"; done
  if command -v iptables > /dev/null; then
    iptables -t raw -C PREROUTING -i lo -j NOTRACK 2> /dev/null || iptables -t raw -I PREROUTING -i lo -j NOTRACK 2> /dev/null
    iptables -t raw -C OUTPUT -o lo -j NOTRACK 2> /dev/null || iptables -t raw -I OUTPUT -o lo -j NOTRACK 2> /dev/null
  fi
  # prep packs a disk3 bundle unless TL_FRONT_DISK3 names one: a placeholder (build makes the arms')
  local ph=$M/placeholder; printf '#!/bin/sh\nexit 0\n' > "$ph"; chmod +x "$ph"
  TL_FRONT_DISK3=$ph sh scripts/storage/stage100.sh prep || return 1
  # on a fresh box prep mounts the data disk over $SD, hiding what was made under it before
  mkdir -p "$M" "$RS" "$SX"; git_wrap
  host_line > "$M/host"; cat "$M/host" >&2
}
host_line() {
  local gov dmi mdc
  gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2> /dev/null || echo none)
  dmi=$(cat /sys/class/dmi/id/product_uuid 2> /dev/null || echo unknown)
  echo "host $(hostname) server_id ${SERVER_ID:-unknown} dmi_uuid $dmi kernel $(uname -r) cpus $(nproc) governor $gov"
  echo "cpu $(lscpu | sed -n 's/^Model name: *//p' | head -n 1)"
  echo "mem_gib $(free -g | awk '/^Mem:/ { print $2 }')"
  echo "data $(findmnt -no SOURCE,FSTYPE,OPTIONS -T "$SD" 2> /dev/null | head -n 1) dev $(dev_of "$SD")"
  [ ! -r /proc/mdstat ] || echo "mdstat $(grep -A1 '^md' /proc/mdstat | tr -s ' \n' ' ')"
  mdc=$(cat /sys/block/md*/md/chunk_size 2> /dev/null | head -n 1); echo "md_chunk_bytes ${mdc:-none}"
  echo "checkout $(g rev-parse --short=12 HEAD 2> /dev/null)"
}

build_one() { # sha kind
  local sha=$1 kind=$2 wt out lg sf t0 s
  s=$(s12 "$sha"); wt=$M/wt/$s; out=$(bundle_of "$sha" "$kind"); lg=$out.log
  if [ -x "$out" ] && [ -n "$(bmeta "$out" elf)" ]; then log "build $s $kind: kept $out"; return 0; fi
  mkdir -p "$M/wt" "$M/bundle"
  # one worktree per ref; its bootstrap once (the d3 and xd builds of a ref wait for it)
  (
    flock 9
    [ -d "$wt" ] || g worktree add -q --detach "$wt" "$sha" || exit 1
    [ -f "$wt/.mio_boot" ] || { (cd "$wt" && sh scripts/bootstrap.sh) > "$M/bundle/$s.boot.log" 2>&1 && touch "$wt/.mio_boot"; }
  ) 9> "$M/wt/.$s.lock" || { log "build $s: worktree or bootstrap failed ($M/bundle/$s.boot.log)"; return 1; }
  [ -f "$wt/.mio_boot" ] || { log "build $s: bootstrap failed ($M/bundle/$s.boot.log)"; return 1; }
  t0=$(date +%s)
  case $kind in
  d3) (cd "$wt" && STATE_FILES=disk3 TL_SYMS=1 sh scripts/harness/pack.sh "$out.tmp") > "$lg" 2>&1 ;;
  xd) (cd "$wt" && STATE_FILES=xe XE_COLD=disk3 TL_SYMS=1 sh scripts/harness/pack.sh "$out.tmp") > "$lg" 2>&1 ;;
  esac || { log "build $s $kind failed: $(tail -n 3 "$lg" | tr '\n' ' ')"; return 1; }
  [ ! -f "$out.tmp.syms" ] || mv "$out.tmp.syms" "$out.syms"
  mv "$out.tmp" "$out"
  sf=$(bmeta "$out" state_files)
  case $kind:$sf in d3:disk3 | xd:xe) ;; *) log "build $s $kind: the bundle says state_files=${sf:-unknown}"; return 1 ;; esac
  log "build $s $kind: $out state_files=$sf root=$(bmeta "$out" root) elf=$(bmeta "$out" elf) ($(( $(date +%s) - t0 )) s)"
}
do_build() {
  need_arms
  local a w want=';' st=0 n=0 jobs=()
  # every arm's bundle, and the disk3 bundle of each ref an import uses
  for a in "${ARMS[@]}"; do parse_arm "$a"; w="$A_SHA $A_KIND"; case $want in *";$w;"*) ;; *) want="$want$w;" ;; esac; done
  for a in "${ARMS[@]}"; do
    parse_arm "$a"; w="$A_SHA d3"; case $want in *";$w;"*) ;; *) want="$want$w;" ;; esac
    [ "$IMPORT" = per-ref ] || break
  done
  IFS=';' read -ra jobs <<< "$want"
  for w in "${jobs[@]}"; do
    [ -n "$w" ] || continue
    # shellcheck disable=SC2086 # "sha kind"
    build_one $w & n=$((n + 1))
    if [ $n -ge "$BUILD_JOBS" ]; then wait -n || st=1; n=$((n - 1)); fi
  done
  while [ $n -gt 0 ]; do wait -n || st=1; n=$((n - 1)); done
  return $st
}

do_data() { sh scripts/storage/stage100.sh data; }

# the import every run of DS copies: $SD/dd/tempolang@disk3-$DS (xe_box.sh d3run's), made by a ref's
# disk3 bundle; per-ref imports wait in $M/imp/<sha12>-$DS and are renamed into place (place_import)
imp_dir() { echo "$SD/dd/tempolang@disk3-$DS"; }
import_one() { # sha
  local b; b=$(bundle_of "$1" d3); [ -x "$b" ] || { log "import: no bundle $b (build first)"; return 1; }
  rm -rf "$(imp_dir)"
  TL_FRONT_DISK3=$b GROUP=mio-imp-$(s12 "$1")-$DS-$(date +%s) AXES=import sh scripts/storage/stage100.sh import tempolang@disk3 || return 1
  [ -n "$(ls -A "$(imp_dir)" 2> /dev/null)" ] || { log "import of $DS by $(s12 "$1") left $(imp_dir) empty"; return 1; }
  echo "$1 $(ddbytes "$(imp_dir)")" > "$(imp_dir).mio"
  log "import $DS by $(s12 "$1"): $(cat "$(imp_dir).mio")"
}
do_import() {
  need_arms
  local a sha
  if [ "$IMPORT" = shared ]; then
    parse_arm "${ARMS[0]}"; sha=$A_SHA
    if [ -n "$(ls -A "$(imp_dir)" 2> /dev/null)" ] && [ "$(cut -d' ' -f1 "$(imp_dir).mio" 2> /dev/null)" = "$sha" ]; then
      log "import $DS: kept ($(cat "$(imp_dir).mio"))"; return 0
    fi
    import_one "$sha"; return
  fi
  [ "$IMPORT" = per-ref ] || die "IMPORT is shared or per-ref"
  mkdir -p "$M/imp"
  for a in "${ARMS[@]}"; do
    parse_arm "$a"; sha=$A_SHA
    [ ! -d "$M/imp/$(s12 "$sha")-$DS" ] || continue
    [ "$(cat "$M/imp/placed-$DS" 2> /dev/null)" != "$sha" ] || continue
    place_import none || return 1
    import_one "$sha" || return 1
    mv "$(imp_dir)" "$M/imp/$(s12 "$sha")-$DS" && mv "$(imp_dir).mio" "$M/imp/$(s12 "$sha")-$DS.mio" || return 1
  done
}
place_import() { # sha (or none): that ref's import at imp_dir (IMPORT=per-ref); renames only, one filesystem
  [ "$IMPORT" = per-ref ] || return 0
  local cur; cur=$(cat "$M/imp/placed-$DS" 2> /dev/null)
  [ "$cur" != "$1" ] || return 0
  if [ -n "$cur" ] && [ "$cur" != none ] && [ -d "$(imp_dir)" ]; then
    mv "$(imp_dir)" "$M/imp/$(s12 "$cur")-$DS" && mv "$(imp_dir).mio" "$M/imp/$(s12 "$cur")-$DS.mio" || return 1
  fi
  echo none > "$M/imp/placed-$DS"
  [ "$1" != none ] || return 0
  [ -d "$M/imp/$(s12 "$1")-$DS" ] || { log "no import of $DS for $(s12 "$1") (mio_ab.sh import)"; return 1; }
  mv "$M/imp/$(s12 "$1")-$DS" "$(imp_dir)" && mv "$M/imp/$(s12 "$1")-$DS.mio" "$(imp_dir).mio" && echo "$1" > "$M/imp/placed-$DS"
}

# one d3run row: run_one TAG ARM [VAR=value ...] (harness settings for xe_box.sh, before the arm's env)
run_one() {
  local tag=$1 arm=$2 sha b dev sp st dd; shift 2
  parse_arm "$arm"; sha=$A_SHA; b=$(bundle_of "$sha" "$A_KIND")
  [ -x "$b" ] || { log "$tag: no bundle $b (build first)"; return 1; }
  place_import "$sha" || return 1
  [ -n "$(ls -A "$(imp_dir)" 2> /dev/null)" ] || { log "$tag: no import at $(imp_dir) (mio_ab.sh import)"; return 1; }
  # xe_box.sh refuses a TAG with results; FORCE=1 deletes them (ours with them)
  [ "${FORCE:-0}" != 1 ] || rm -f "$SX/$tag".*
  [ ! -e "$SX/$tag.log" ] || { log "$tag has results ($SX/$tag.*): another RUNID, or FORCE=1"; return 1; }
  cut -d' ' -f2- "$(imp_dir).mio" > "$SX/$tag.dd0"
  # RA_KB: the data devices' readahead for this run, every device's own value put back after it
  if [ -n "$A_RAKB" ]; then
    command -v blockdev > /dev/null || { log "$tag: RA_KB needs blockdev"; return 1; }
    RA_SAVED=$(ra_get)
    [ -n "$RA_SAVED" ] || { log "$tag: RA_KB: no data device under $SD"; return 1; }
    trap 'ra_restore; exit 130' INT TERM
    if ! ra_set $((A_RAKB * 2)); then
      ra_restore; trap - INT TERM
      log "$tag: RA_KB=$A_RAKB: blockdev --setra failed"; return 1
    fi
    echo "ra_kb $A_RAKB set $((A_RAKB * 2)) before $RA_SAVED during $(ra_get)" > "$SX/$tag.ra"
  else
    echo "ra_kb default during $(command -v blockdev > /dev/null && ra_get)" > "$SX/$tag.ra"
  fi
  dev=$(dev_of "$SD"); rm -f "$SX/$tag.disk.stop"
  ( [ -n "$dev" ] || exit 0
    echo "dev $dev"
    while [ ! -e "$SX/$tag.disk.stop" ]; do
      awk -v d="$dev" -v t="$(date +%s%3N)" '$3 == d { print t, $6, $10; exit }' /proc/diskstats; sleep 0.5
    done ) > "$SX/$tag.disk" & sp=$!
  log "$tag: $A_LABEL ($A_KIND, $(s12 "$sha")) env: ${A_ENV[*]:-none} readahead: $(cut -d' ' -f2- "$SX/$tag.ra")"
  # the run's datadir copy (load.sh's $SD/dd/load-tempolang-$DS) after its phases, before the node stops
  dd=$SD/dd/load-tempolang-$DS
  LOAD_AFTER="echo alloc \$(du -s -B1 '$dd' | cut -f1) apparent \$(du -s -B1 --apparent-size '$dd' | cut -f1) > '$SX/$tag.dd1'" \
    VERIFY=0 bash scripts/engine/xe_box.sh d3run "$tag" "$b" "$@" ${LOADW[@]+"${LOADW[@]}"} TL_D3X_LOG=1 "${A_ENV[@]}" 2>&1 | tee "$SX/$tag.log"
  st=${PIPESTATUS[0]}
  touch "$SX/$tag.disk.stop"; wait "$sp" 2> /dev/null; rm -f "$SX/$tag.disk.stop"
  if [ -n "$A_RAKB" ]; then
    ra_restore; trap - INT TERM
    echo "after $(ra_get)" >> "$SX/$tag.ra"
  fi
  return "$st"
}
# the load's own settings every run gets (header: WORKLOAD, LOAD_DROP, LOAD_DROP_S, DISK_CEIL)
LOADW=()
for v in WORKLOAD LOAD_DROP LOAD_DROP_S DISK_CEIL; do [ -z "${!v:-}" ] || LOADW+=("$v=${!v}"); done
new_runid() {
  [ -n "${RUNID:-}" ] || RUNID=mio-$(date -u +%m%dT%H%M%S)
  echo "$RUNID" > "$M/runid"
}
do_ab() {
  need_arms
  new_runid
  local n=${#ARMS[@]} r i k tag st=0
  cp "$M/arms" "$RS/$RUNID.arms"
  [ ! -f "$M/host" ] || cp "$M/host" "$RS/$RUNID.host"
  # the all-core clock on CPUS 0-7 once up front (xe_box.sh gate: turbostat's Bzy_MHz under a spin
  # load); every run's row also carries its own gate_mhz, taken just before its load
  bash scripts/engine/xe_box.sh gate > "$RS/$RUNID.gate" 2>&1 || :
  sed 's/^/gate: /' "$RS/$RUNID.gate" >&2
  log "ab $RUNID: $n arms x N=$N on $DS, $TPS tx/s offered, phases '$PHASES' of $DURATION s"
  for ((r = 0; r < N; r++)); do
    for ((i = 0; i < n; i++)); do
      k=$(( (i + r) % n )); parse_arm "${ARMS[$k]}"; tag=$RUNID-$A_LABEL-r$((r + 1))
      run_one "$tag" "${ARMS[$k]}" || { st=1; log "$tag: d3run failed (its row may still hold what ran)"; }
      echo "$tag $A_LABEL $A_KIND $(s12 "$A_SHA") $((r + 1)) $DS ra_kb=${A_RAKB:-default}" >> "$RS/$RUNID.runs"
      [ $((r * n + i + 1)) -ge $((N * n)) ] || sleep "$REST"
    done
  done
  return $st
}
do_verify() {
  need_arms
  [ -n "${RUNID:-}" ] || RUNID=$(cat "$M/runid" 2> /dev/null); new_runid
  local a tag st=0 vt
  export DS=$VDS SIZE_MIB=$VSIZE_MIB
  sh scripts/storage/stage100.sh data || return 1
  do_import || return 1
  for a in "${ARMS[@]}"; do
    parse_arm "$a"
    case " ${VERIFY_ARMS:-$A_LABEL} " in *" $A_LABEL "*) ;; *) continue ;; esac
    tag=$RUNID-v-$A_LABEL
    run_one "$tag" "$a" DURATION="$VDURATION" PHASES=cold TPS="$VTPS" || st=1
    echo "$tag $A_LABEL $A_KIND $(s12 "$A_SHA") v $DS ra_kb=${A_RAKB:-default}" >> "$RS/$RUNID.vruns"
    vt=$(date +%s)
    VERIFY_TL=${VERIFY_TL:-0} bash scripts/engine/xe_box.sh verify "$tag" 2>&1 | tee "$SX/$tag.verify"
    [ "${PIPESTATUS[0]}" = 0 ] || st=1
    echo "verify_wall_s $(( $(date +%s) - vt ))" >> "$SX/$tag.verify"
  done
  return $st
}
do_sum() {
  local id=${1:-${RUNID:-$(cat "$M/runid" 2> /dev/null)}}
  [ -n "$id" ] || die "sum: no RUNID"
  python3 -I scripts/engine/mio_sum.py "$RS" "$id" | tee "$RS/$id.sum.txt"
}
# a run's text results in one archive to copy off the box ($M/RUNID-results.tgz): its lists, the rows
# (jsonl, the load's .out, mio/TAG.*, verify and Rust replay summaries), the steps' timings and each
# run's node log with load.sh's per-phase files; not the block stores or chains (TAG.store, TAG.chain*)
do_collect() {
  local id=${1:-${RUNID:-$(cat "$M/runid" 2> /dev/null)}} l t lst
  [ -n "$id" ] || die "collect: no RUNID"
  lst=$M/$id.files; : > "$lst"
  for f in "$RS/$id".* "$M/steps" "$M/host" "$M"/bundle/*.log; do [ ! -f "$f" ] || echo "$f" >> "$lst"; done
  for t in $(cat "$RS/$id.runs" "$RS/$id.vruns" 2> /dev/null | cut -d' ' -f1); do
    for f in "$RS/$t".* "$SX/$t".*; do
      case $f in *.store | *.chain | *.chain.* | *.tree.jsonl) ;; *) [ ! -f "$f" ] || echo "$f" >> "$lst" ;; esac
    done
    [ ! -f "$RS/$t.rust/summary" ] || echo "$RS/$t.rust/summary" >> "$lst"
    [ ! -f "$RS/$t.rust/result.json" ] || echo "$RS/$t.rust/result.json" >> "$lst"
    l=$(cat "$RS/$t.logname" 2> /dev/null)
    [ -z "$l" ] || [ ! -f "$l" ] || echo "$l" >> "$lst"
    [ -z "$l" ] || for f in "$l".d/blocks-*.jsonl "$l".d/sum-* "$l".d/offer-* "$l".d/txgen-*.log; do [ ! -f "$f" ] || echo "$f" >> "$lst"; done
  done
  tar -czf "$M/$id-results.tgz" -P -T "$lst" 2> /dev/null || tar -czf "$M/$id-results.tgz" -P -T "$lst" --ignore-failed-read
  log "collect $id: $M/$id-results.tgz ($(du -h "$M/$id-results.tgz" | cut -f1), $(wc -l < "$lst") files)"
}

case $cmd in
setup) step setup do_setup ;;
build) step build do_build ;;
data) step data do_data ;;
import) step import do_import ;;
ab) step ab do_ab ;;
verify) step verify do_verify ;;
sum) do_sum "$@" ;;
collect) do_collect "$@" ;;
all | dry)
  need_arms
  step setup do_setup || exit 1
  step build do_build || exit 1
  step data do_data || exit 1
  step import do_import || exit 1
  step ab do_ab
  if [ "$cmd" = dry ] || [ "${VERIFY_AFTER:-0}" = 1 ]; then step verify do_verify; fi
  do_sum; do_collect ;;
*) die "usage: mio_ab.sh all|setup|build|data|import|ab|verify|sum|collect|dry [ARM...] (the header)" ;;
esac

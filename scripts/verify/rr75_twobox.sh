#!/bin/bash
# rr75_twobox.sh: the 75 GiB two-box Rust replay (docs: scripts/verify/rr75_twobox.md).
# A load box runs the tempolang loads (scripts/engine/xe_box.sh d3run ... VERIFY=0);
# a replay box regenerates the same bloat75gf, imports it into stock Rust tempo
# 1.19.0, builds rr_patch natively, marks the base with check-base --root and
# replays every chain with RR_INCR=1. Run from a tempolang checkout's root, as a
# sudo-capable user (not root), on m4-metal-large boxes (Ubuntu 24.04).
#
#   bash scripts/verify/rr75_twobox.sh xfs            replay box, before data: free NVMe disks
#                                                     as RAID0 XFS (reflink=1) at /data, so each
#                                                     replay's copy of the 184 GB base is a reflink
#   bash scripts/verify/rr75_twobox.sh data           both boxes: stage100.sh prep + data at 75 GiB,
#                                                     the dump's sha256 in $SD/$DS/dump.sha256
#   bash scripts/verify/rr75_twobox.sh setup-load     load box only, after data: xe_box.sh setup
#   bash scripts/verify/rr75_twobox.sh base           replay box: stock tempo-reth 1.19.0's import
#                                                     of the dump (rust_replay.sh base, ~80 min)
#   bash scripts/verify/rr75_twobox.sh build-rrp      replay box: rr_patch built natively, checked
#                                                     for TEMPO_RR_INCREMENTAL, installed in $SD/bin
#   bash scripts/verify/rr75_twobox.sh check-base     replay box, after base and build-rrp:
#                                                     rust_replay.sh check-base --root
#   bash scripts/verify/rr75_twobox.sh pack-chains DIR TAG...
#                                                     load box: each TAG's block store and node log,
#                                                     the run's genesis and the dataset's metadata
#   bash scripts/verify/rr75_twobox.sh recv PORT DIR FROM_IP
#   bash scripts/verify/rr75_twobox.sh send HOST PORT DIR PATH...
#                                                     a tar stream over TCP (nc), sha256 on both ends
#                                                     (~0.9 GB/s between two FRA boxes)
#   bash scripts/verify/rr75_twobox.sh stage-chains DIR
#                                                     replay box: DIR's chains into $SD/results, the
#                                                     run's genesis into $SD/$DS/node-devnet
#   bash scripts/verify/rr75_twobox.sh replay TAG...  replay box: xe_box.sh rverify of every TAG at
#                                                     once, blocks 1..N (N, hash: the node log's last
#                                                     F line), RR_INCR=1 with the patched binary
# Env: SD (/data/storage), DS (bloat75gf), SIZE_MIB (76800), BLOAT_BALANCE (16777215),
# BIN_FROM (prebuilt tempo-xtask, txgen-tempo, bench for stage100.sh prep).
set -u
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R" || exit 1
export SD=${SD:-/data/storage} DS=${DS:-bloat75gf}
export SIZE_MIB=${SIZE_MIB:-76800} BLOAT_BALANCE=${BLOAT_BALANCE:-16777215}
RRP=$SD/bin/tempo-1.19.0-rrp
log() { echo "rr75 $(date -u +%H:%M:%S): $*" >&2; }
die() { log "$*"; exit 1; }
cmd=${1:?usage: rr75_twobox.sh xfs|data|setup-load|base|build-rrp|check-base|pack-chains|recv|send|stage-chains|replay}; shift
pkgs() { command -v "$1" > /dev/null || sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${2:-$1}" > /dev/null; }
case $cmd in
xfs)
  mountpoint -q /data && die "/data is mounted already: run xfs on a fresh box, before data"
  pkgs mkfs.xfs xfsprogs; pkgs mdadm
  devs=; for d in /dev/nvme*n1; do
    [ -b "$d" ] || continue
    [ "$(lsblk -no NAME "$d" | wc -l)" = 1 ] && [ -z "$(lsblk -no FSTYPE,MOUNTPOINT "$d" | tr -d ' \n')" ] && devs="$devs $d"
  done
  set -- $devs; [ $# -gt 0 ] || die "no free NVMe disk"
  if [ $# -gt 1 ]; then sudo mdadm --create /dev/md/data --run --level=0 --raid-devices=$# "$@" > /dev/null 2>&1; dev=/dev/md/data; else dev=$1; fi
  log "formatting $dev ($*) as XFS with reflink at /data"
  sudo mkfs.xfs -q -f -m reflink=1 "$dev" && sudo mkdir -p /data && sudo mount -o noatime "$dev" /data || die "mkfs/mount failed"
  sudo mkdir -p "$SD"; sudo chown "$(id -un):" "$SD"; findmnt /data ;;
data)
  pkgs git; pkgs jq
  [ -z "${BIN_FROM:-}" ] || chmod +x "$BIN_FROM"/*
  # prep installs packages, mounts /data (ext4 RAID0 unless xfs mounted it) and the
  # binaries (tempo-reth 1.19.0 release, tempo-xtask, txgen); TL_FRONT_DISK3 names a
  # placeholder so prep packs no disk3 bundle here (pack the run's bundle with xe_box.sh pack)
  sudo -E env ${BIN_FROM:+BIN_FROM=$BIN_FROM} TL_FRONT_DISK3=/bin/true sh scripts/storage/stage100.sh prep || die "prep failed"
  sudo chown "$(id -un):" "$SD"
  # bloat75gf (SIZE_MIB=76800): 43 s on m4-metal-large; 1,264,291,332 slots, 80,914,828,584 bytes
  sudo -E sh scripts/storage/stage100.sh data || die "data failed"
  sha256sum "$SD/$DS/state_bloat.bin" | sudo tee "$SD/$DS/dump.sha256"
  # bloat75gf at SIZE_MIB=76800 BLOAT_BALANCE=16777215: 188029a52aa0af38b651a0685916af6ea13c1074b9770100ffcd819f4867db65
  ;;
setup-load)
  # xe_box.sh setup runs stage100.sh data with SIZE_MIB=1024: it finds the 75 GiB
  # dump's counts there and keeps it, so run it only after data
  [ -f "$SD/$DS/counts" ] || die "no $SD/$DS/counts: run data first (setup alone would make a 1 GiB $DS)"
  sudo -E bash scripts/engine/xe_box.sh setup ;;
base)
  # stock Rust (RR_INCR unset): init + init-from-binary-dump into
  # $SD/dd/rr-<tempo-reth sha256 16>-$DS (rr-1cd1dc372c0e31db-bloat75gf for the
  # 1.19.0 release); 80 min at bloat75gf, 184 GB
  t=$(date +%s); sudo -E bash scripts/verify/rust_replay.sh base || die "base import failed"
  log "base done in $(( $(date +%s) - t )) s" ;;
build-rrp)
  # natively, with this box's own cargo: a cargo wrapper that builds on another
  # machine does not see the patched reth checkout under $SD/cargo-rrp and gives a
  # stock binary (no TEMPO_RR_INCREMENTAL in it), whose replays rebuild the whole
  # trie at block 1 (~35 min a chain at 75 GiB)
  pkgs patch
  [ -x "$HOME/.cargo/bin/cargo" ] || curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal > /dev/null
  . "$HOME/.cargo/env"
  out=$HOME/rrp/tempo-1.19.0-rrp; mkdir -p "$(dirname "$out")"
  bash scripts/verify/rust_replay.sh build-rrp "$out" || die "build-rrp failed"
  n=$(strings "$out" | grep -c TEMPO_RR_INCREMENTAL)
  [ "$n" -gt 0 ] || die "$out holds no TEMPO_RR_INCREMENTAL: built without the patch"
  sudo install -m 755 "$out" "$RRP"; sudo install -m 755 "$out-trie-check" "$RRP-trie-check"; sudo install -m 644 "$out.rr_patch" "$RRP.rr_patch"
  log "$RRP: $("$RRP" --version | head -n 1), TEMPO_RR_INCREMENTAL x$n, rr_patch $(cut -c1-16 "$RRP.rr_patch")" ;;
check-base)
  # rr_trie_check over the base, read-only: the stored trie's root against the dump
  # import's, and 256 sampled storage leaves; marks the base base_trie_ok=root
  # (.rr_trie_root). Under 1 min at bloat75gf. Run again on a box that received
  # the base, with that box's own checker
  [ "$(strings "$RRP" | grep -c TEMPO_RR_INCREMENTAL)" -gt 0 ] || die "$RRP is not patched: build-rrp"
  sudo -E env RR_INCR=1 RETH="$RRP" bash scripts/verify/rust_replay.sh check-base --root "$SD/results/checkbase-root" ;;
pack-chains)
  dir=${1:?pack-chains DIR TAG...}; shift; mkdir -p "$dir"
  for t; do
    lg=$(cat "$SD/results/$t.logname") || die "$t: no $SD/results/$t.logname"
    sudo cp "$SD/results/$t.store" "$dir/"; sudo cp "$lg" "$dir/$t.nodelog"
    sudo cp "$SD/results/$t.jsonl" "$SD/results/$t.producer" "$dir/" 2> /dev/null
  done
  # the genesis the run's node started on (load.sh regenesises onto it) and the
  # dataset's own genesis and counts, which the replay's block-0 check reads
  sudo cp "$SD/$DS/node-devnet/genesis.json" "$dir/node-devnet.genesis.json"
  sudo cp "$SD/$DS/genesis.json" "$SD/$DS/counts" "$SD/$DS/dump.sha256" "$dir/" 2> /dev/null
  sudo chown -R "$(id -un):" "$dir"; (cd "$dir" && rm -f SHA256SUMS && sha256sum -- * > ../.rr75.sums && mv ../.rr75.sums SHA256SUMS); cat "$dir/SHA256SUMS" ;;
recv)
  port=${1:?recv PORT DIR FROM_IP}; dir=${2:?recv PORT DIR FROM_IP}; from=${3:?recv PORT DIR FROM_IP}
  pkgs nc netcat-openbsd
  # these boxes' INPUT policy is DROP: let the sender's address in on the port
  sudo iptables -C INPUT -s "$from" -p tcp --dport "$port" -j ACCEPT 2> /dev/null ||
    sudo iptables -I INPUT 1 -s "$from" -p tcp --dport "$port" -j ACCEPT
  sudo mkdir -p "$dir"; log "listening on $port into $dir"
  nc -l -p "$port" | tee >(sha256sum > "$HOME/recv-$port.sha256") | sudo tar x -C "$dir"
  log "received, rc ${PIPESTATUS[*]}"; sleep 2; cat "$HOME/recv-$port.sha256" ;;
send)
  host=${1:?send HOST PORT DIR PATH...}; port=${2:?}; dir=${3:?}; shift 3
  pkgs nc netcat-openbsd
  t=$(date +%s)
  sudo tar c -C "$dir" "$@" | tee >(sha256sum > "$HOME/send-$port.sha256") | nc -q 5 "$host" "$port"
  log "sent, rc ${PIPESTATUS[*]}, $(( $(date +%s) - t )) s"; sleep 2; cat "$HOME/send-$port.sha256" ;;
stage-chains)
  dir=${1:?stage-chains DIR}
  sudo mkdir -p "$SD/results" "$SD/$DS/node-devnet"
  (cd "$dir" && sha256sum -c --quiet SHA256SUMS) || die "$dir: SHA256SUMS does not match (pack-chains writes it)"
  sudo cp "$dir"/*.store "$dir"/*.nodelog "$SD/results/"
  for f in "$dir"/*.jsonl "$dir"/*.producer; do [ -f "$f" ] && sudo cp "$f" "$SD/results/"; done
  sudo cp "$dir/node-devnet.genesis.json" "$SD/$DS/node-devnet/genesis.json"
  for f in genesis.json counts; do [ -f "$SD/$DS/$f" ] || sudo cp "$dir/$f" "$SD/$DS/"; done
  ls -la "$SD/results" ;;
replay)
  [ $# -gt 0 ] || die "replay TAG..."
  [ "$(strings "$RRP" | grep -c TEMPO_RR_INCREMENTAL)" -gt 0 ] || die "$RRP is not patched: build-rrp"
  b=$(ls -d "$SD"/dd/rr-*-"$DS" 2> /dev/null | head -n 1)
  [ -f "$b/.rr_trie_root" ] || die "base $b is not marked: check-base"
  for t; do
    # N and the hash of the run's last finalized block, from the node log's F lines
    read -r n h < <(awk '$1 == "F" { for (i = 4; i <= NF; i++) if ($i ~ /^n=/) { n = substr($i, 3) + 0; if (n >= m) { m = n; d = $3 } } } END { print m + 0, d }' "$SD/results/$t.nodelog")
    [ "${n:-0}" -gt 0 ] || die "$t: no finalized block in $SD/results/$t.nodelog"
    echo "$SD/results/$t.nodelog" | sudo tee "$SD/results/$t.logname" > /dev/null
    log "$t: rverify blocks 1..$n, block $n $h"
    ( sudo -E env VERIFY_RETH="$RRP" RR_INCR=1 bash scripts/engine/xe_box.sh rverify "$t" "$n" "$h" > "$HOME/rv-$t.log" 2>&1
      log "$t: rverify rc=$?: $(tail -n 1 "$HOME/rv-$t.log")" ) &
  done
  wait
  for t; do jq -c '{chain, blocks, accepted, all_ok, first_bad, rust_version, base_trie_ok, wall_s}' "$SD/results/$t.rust/result.json"; done ;;
*) die "unknown command $cmd" ;;
esac

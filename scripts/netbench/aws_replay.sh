#!/bin/bash
# aws_replay.sh: Rust tempo re-executes an AWS netbench run's chains block by
# block (scripts/verify/rust_replay.sh), every phase validator 0 exported
# (cloud-artifacts/<region>/validator-0/chain/<phase>.br.zst, the workflow
# branch's chain export after each phase) from the state that run started on:
# the benchmark's state bloat (tempo-xtask generate-state-bloat --size
# <bloat MiB> --token 0..3, made here once and checked against the sha256 the
# run's chain-identity/ names, so a different file is refused rather than
# replayed) dumped under the run's genesis.json.
#
#   bash scripts/netbench/aws_replay.sh RUN_DIR [PHASE ...]
#       RUN_DIR  an aws.sh download (results/netbench-<utc>/r1-xe-d3, OUT/r<n>-ab)
#       PHASE    baseline-1, feature-1 (default: every exported phase)
# Writes RUN_DIR/rr-<phase>/ (rust_replay.sh's OUT: summary, result.json) and
# prints one line a phase: "aws_replay: <run> <phase> <rust_replay summary>".
# Exit 0 only when every phase is all_ok.
# Known gap (2026-12-01): it rejects every chain at block 1, Rust's own
# (run 46533732581) included, with block 0 matching, so the state rebuilt here
# is not yet the benchmark snapshot's; an AWS chain counts as replayed only
# once this accepts a Rust chain.
# Env: SD (/data/storage), RETH (default $SD/bin/tempo-1.19.0, downloaded from
# the v1.19.0 release when missing), XTASK (tempo-xtask; default built from
# tempoxyz/tempo at XTASK_REF, tempo/v1.19.0, into $SD/bin/tempo-xtask-<ref>),
# RR_CHUNK (rust_replay.sh's; default 0, every block on its own).
set -u
R=$(cd "$(dirname "$0")/../.." && pwd)
export SD=${SD:-/data/storage}
run=${1:?usage: aws_replay.sh RUN_DIR [PHASE ...]}; shift
run=$(cd "$run" && pwd) || exit 1
log() { echo "aws_replay $(date -u +%H:%M:%S): $*" >&2; }
die() { log "$*"; exit 1; }
mkdir -p "$SD/bin"
RETH=${RETH:-$SD/bin/tempo-1.19.0}
if [ ! -x "$RETH" ]; then
  a=tempo-v1.19.0-x86_64-unknown-linux-gnu; t=$(mktemp -d)
  curl -sfL "https://github.com/tempoxyz/tempo/releases/download/tempo%2Fv1.19.0/$a.tar.gz" | tar -xz -C "$t" || die "no v1.19.0 release"
  mv "$t/$a" "$RETH"; rm -rf "$t"
fi
mib=$(jq -r '.size_mib // empty' "$run"/chain-identity/state-bloat_*_state-bloat-cache.json 2> /dev/null | head -n 1)
want=$(cut -d' ' -f1 "$run"/chain-identity/state-bloat_*_state_bloat.bin.sha256 2> /dev/null | head -n 1)
[ -n "$mib" ] && [ -n "$want" ] || die "no chain-identity/ bloat marker in $run (runs before the chain export carry none)"
DS=aws-bloat$mib; export DS
d=$SD/$DS; mkdir -p "$d"
if [ ! -s "$d/state_bloat.bin" ] || [ "$(cat "$d/state_bloat.bin.sha256" 2> /dev/null)" != "$want" ]; then
  XTASK_REF=${XTASK_REF:-tempo/v1.19.0}
  X=${XTASK:-$SD/bin/tempo-xtask-$(echo "$XTASK_REF" | tr / -)}
  if [ ! -x "$X" ]; then
    command -v cargo > /dev/null || { [ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"; }
    command -v cargo > /dev/null || { curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal > /dev/null && . "$HOME/.cargo/env"; } || die "no cargo"
    src=$SD/src/tempo-xtask; rm -rf "$src"; mkdir -p "$src"
    curl -sfL "https://codeload.github.com/tempoxyz/tempo/tar.gz/refs/tags/$XTASK_REF" | tar -xz --strip-components 1 -C "$src" ||
      { git clone -q https://github.com/tempoxyz/tempo "$src" && git -C "$src" checkout -q "$XTASK_REF"; } || die "no tempo source at $XTASK_REF"
    log "building tempo-xtask at $XTASK_REF"
    (cd "$src" && VERGEN_GIT_SHA=0000000000000000000000000000000000000000 VERGEN_GIT_DESCRIBE=$XTASK_REF VERGEN_GIT_DIRTY=false VERGEN_IDEMPOTENT=1 \
      cargo build --release -q -p tempo-xtask) || die "tempo-xtask build failed"
    cp "$src/target/release/tempo-xtask" "$X"
  fi
  log "generating $mib MiB of state bloat with $X"
  "$X" generate-state-bloat --size "$mib" --out "$d/state_bloat.bin" --token 0 --token 1 --token 2 --token 3 > "$d/gen.log" 2>&1 ||
    { tail -5 "$d/gen.log" >&2; die "generate-state-bloat failed"; }
  got=$(sha256sum "$d/state_bloat.bin" | cut -d' ' -f1)
  [ "$got" = "$want" ] || die "generated bloat sha256 $got, the run's is $want: not the state the run started on"
  echo "$got" > "$d/state_bloat.bin.sha256"
fi
# the dataset's genesis: init's spec under the dump (rust_replay.sh then
# regenesises onto each run's own genesis.json)
[ -s "$d/genesis.json" ] || cp "$run/genesis.json" "$d/genesis.json"
[ $# -gt 0 ] || set -- $(ls "$run"/cloud-artifacts/*/validator-0/chain/*.br.zst 2> /dev/null | sed 's|.*/||; s|\.br\.zst$||')
[ $# -gt 0 ] || die "no validator-0 chain export in $run"
rc=0
for ph in "$@"; do
  c=$(ls "$run"/cloud-artifacts/*/validator-0/chain/"$ph".br.zst 2> /dev/null | head -n 1)
  g=$run/genesis-$(echo "$ph" | sed 's/-[0-9]*$//').json; [ -s "$g" ] || g=$run/genesis.json
  if [ -z "$c" ]; then echo "aws_replay: $(basename "$run") $ph no chain export"; rc=1; continue; fi
  RETH=$RETH RR_CHUNK=${RR_CHUNK:-0} bash "$R/scripts/verify/rust_replay.sh" run "$c" "$g" "$run/rr-$ph" > "$run/rr-$ph.log" 2>&1 || rc=1
  rm -rf "$run/rr-$ph/chain" "$run/rr-$ph/files" "$run/rr-$ph/chain.br"
  echo "aws_replay: $(basename "$run") $ph $(cat "$run/rr-$ph/summary" 2> /dev/null || tail -n 1 "$run/rr-$ph.log")"
done
exit $rc

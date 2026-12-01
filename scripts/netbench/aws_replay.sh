#!/bin/bash
# aws_replay.sh: Rust tempo re-executes an AWS netbench run's chains block by
# block (scripts/verify/rust_replay.sh), every phase validator 0 exported
# (cloud-artifacts/<region>/validator-0/chain/<phase>.br.zst, the workflow
# branch's chain export after each phase) from the state that run started on:
# the benchmark's state snapshot, rebuilt as its builder made it: tempo init
# on the genesis that builder had (the source run's genesis with its
# placeholder validators' ValidatorConfigV2, scripts/netbench/
# aws_snapshot_src.sh: the marker's benchmark_id names the run), then
# init-from-binary-dump of the state bloat (tempo-xtask generate-state-bloat
# --size <bloat MiB> --token 0..3, made here once and checked against the
# sha256 the run's chain-identity/ names), its state root checked against the
# one the builder logged, then regenesis onto each phase's genesis, as the
# validators did.
#
#   bash scripts/netbench/aws_replay.sh RUN_DIR [PHASE ...]
#       RUN_DIR  an aws.sh download (results/netbench-<utc>/r1-xe-d3, OUT/r<n>-ab)
#       PHASE    baseline-1, feature-1 (default: every exported phase)
# Writes RUN_DIR/rr-<phase>/ (rust_replay.sh's OUT: summary, result.json) and
# prints one line a phase: "aws_replay: <run> <phase> <rust_replay summary>".
# Exit 0 only when every phase is all_ok.
# Rebuilt under the run's own genesis.json instead, the same state with the
# run's addresses from the start, Rust rejects every chain at block 1, its own
# included (state root): the regenesised snapshot is not that state. Rebuilt
# as above it accepts the tuned Rust run 46533732581's chain, all 394 blocks.
# Env: SD (/data/storage), RETH (default $SD/bin/tempo-1.19.0, downloaded from
# the v1.19.0 release when missing), XTASK (tempo-xtask; default built from
# tempoxyz/tempo at XTASK_REF, tempo/v1.19.0, into $SD/bin/tempo-xtask-<ref>),
# RR_CHUNK (rust_replay.sh's; default 0, every block on its own), RR_PAR (1:
# the phases replay at once, each in its own copy of the base; 0: in turn).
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
ss=$run/chain-identity/snapshot-source
[ -s "$ss/state_root" ] && [ -s "$ss/validators" ] || sh "$R/scripts/netbench/aws_snapshot_src.sh" "$run" >&2 ||
  die "no snapshot source: run scripts/netbench/aws_snapshot_src.sh $run where gh is logged in"
srun=$(cat "$ss/run"); want_root=$(cat "$ss/state_root")
xtask() { # the tempo-xtask binary, built when missing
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
      cargo build --release -q -p tempo-xtask) >&2 || die "tempo-xtask build failed"
    cp "$src/target/release/tempo-xtask" "$X"
  fi
  echo "$X"
}
d=$SD/aws-bloat$mib; mkdir -p "$d"
if [ ! -s "$d/state_bloat.bin" ] || [ "$(cat "$d/state_bloat.bin.sha256" 2> /dev/null)" != "$want" ]; then
  X=$(xtask) || exit 1
  log "generating $mib MiB of state bloat with $X"
  "$X" generate-state-bloat --size "$mib" --out "$d/state_bloat.bin" --token 0 --token 1 --token 2 --token 3 > "$d/gen.log" 2>&1 ||
    { tail -5 "$d/gen.log" >&2; die "generate-state-bloat failed"; }
  got=$(sha256sum "$d/state_bloat.bin" | cut -d' ' -f1)
  [ "$got" = "$want" ] || die "generated bloat sha256 $got, the run's is $want: not the state the run started on"
  echo "$got" > "$d/state_bloat.bin.sha256"
fi
# The dataset: the bloat under the genesis the snapshot builder inited on, the
# source run's genesis.json with ValidatorConfigV2 as its placeholder
# validators give it (generate-devnet with that run's seed and chain
# parameters; the account is the only one the validators' addresses change).
# rust_replay.sh then regenesises it onto each phase's genesis, as the
# validators did.
DS=aws-bloat$mib-src$srun; export DS
ds=$SD/$DS; mkdir -p "$ds"
ln -sf "$d/state_bloat.bin" "$ds/state_bloat.bin"
if [ ! -s "$ds/genesis.json" ]; then
  X=$(xtask) || exit 1; sg=$ss/genesis.json; t=$(mktemp -d)
  "$X" generate-devnet --output "$t/devnet" --force --image-tag x --genesis-url file:///dev/null \
    --chain-id "$(jq -r .config.chainId "$sg")" --gas-limit "$(jq -r .gasLimit "$sg" | xargs printf '%d')" \
    --general-gas-limit "$(jq -r .config.generalGasLimit "$sg")" --epoch-length "$(jq -r .config.epochLength "$sg")" \
    --validators "$(cat "$ss/validators")" --seed "$(cat "$ss/seed")" --accounts 1010 > "$t/gd.log" 2>&1 ||
    { tail -5 "$t/gd.log" >&2; die "generate-devnet failed"; }
  vc=0xcccccccc00000000000000000000000000000001
  jq --arg vc "$vc" --slurpfile g "$t/devnet/genesis.json" \
    '.alloc |= with_entries(if (.key | ascii_downcase) == $vc then .value = ($g[0].alloc | to_entries | map(select((.key | ascii_downcase) == $vc))[0].value) else . end)' \
    "$sg" > "$ds/genesis.json.tmp" && mv "$ds/genesis.json.tmp" "$ds/genesis.json"
  rm -rf "$t"
fi
b=$(RETH=$RETH bash "$R/scripts/verify/rust_replay.sh" base) || die "base import failed"
got_root=$(sed 's/\x1b\[[0-9;]*m//g' "$b.dump.log" 2> /dev/null | sed -n 's/.*Binary state dump loaded.*state_root=\(0x[0-9a-f]*\).*/\1/p' | tail -n 1)
[ "$got_root" = "$want_root" ] || die "import state root $got_root in $b, the snapshot builder's (run $srun) $want_root: not the benchmark's snapshot"
log "base $b: import state root $got_root = run $srun's snapshot builder's"
[ $# -gt 0 ] || set -- $(ls "$run"/cloud-artifacts/*/validator-0/chain/*.br.zst 2> /dev/null | sed 's|.*/||; s|\.br\.zst$||')
[ $# -gt 0 ] || die "no validator-0 chain export in $run"
# each phase imports into its own copy of the base, so they run at once
# (RR_PAR=0: one after another)
one() { # phase
  ph=$1
  c=$(ls "$run"/cloud-artifacts/*/validator-0/chain/"$ph".br.zst 2> /dev/null | head -n 1)
  g=$run/genesis-$(echo "$ph" | sed 's/-[0-9]*$//').json; [ -s "$g" ] || g=$run/genesis.json
  if [ -z "$c" ]; then echo "aws_replay: $(basename "$run") $ph no chain export"; return 1; fi
  RETH=$RETH RR_CHUNK=${RR_CHUNK:-0} bash "$R/scripts/verify/rust_replay.sh" run "$c" "$g" "$run/rr-$ph" > "$run/rr-$ph.log" 2>&1; r=$?
  rm -rf "$run/rr-$ph/chain" "$run/rr-$ph/files" "$run/rr-$ph/chain.br"
  echo "aws_replay: $(basename "$run") $ph $(cat "$run/rr-$ph/summary" 2> /dev/null || tail -n 1 "$run/rr-$ph.log")"
  return $r
}
rc=0
if [ "${RR_PAR:-1}" = 1 ]; then
  pids=; for ph in "$@"; do one "$ph" & pids="$pids $!"; done
  for p in $pids; do wait "$p" || rc=1; done
else
  for ph in "$@"; do one "$ph" || rc=1; done
fi
exit $rc

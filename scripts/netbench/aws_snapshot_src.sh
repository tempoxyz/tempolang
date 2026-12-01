#!/bin/sh
# aws_snapshot_src.sh: what an AWS netbench run's state snapshot was built
# from. The snapshot is built once, by an earlier run (the marker's
# benchmark_id), before that run's validators exist: its builder inits the
# datadir on a first genesis made with placeholder validator addresses
# (10.255.0.<i>:<port>, the run log's first "Validators:" line), then imports
# the state bloat. Every run that restores it, that one included, then
# regenesises onto its own genesis (--sync-validator-config-v2), which
# rewrites ValidatorConfigV2 but leaves the rest. So the source genesis is
# the source run's own genesis.json with ValidatorConfigV2 as the
# placeholders give it (aws_replay.sh regenerates that account with
# tempo-xtask generate-devnet), and its state root after the import, which
# the builder logged, is what aws_replay.sh checks its rebuild against.
# This fetches, into RUN_DIR/chain-identity/snapshot-source/:
#   genesis.json  the source run's genesis.json (real validator addresses)
#   validators    the placeholder list its builder's genesis was made with
#   seed          generate-devnet's --seed for that run (benchmark_config)
#   state_root    the builder's state root after the import (Rust's
#                 init-from-binary-dump, or tempolang's import root=)
#   run           the source run's id
# Needs gh with read access to the workflow repository.
#
#   sh scripts/netbench/aws_snapshot_src.sh RUN_DIR
# Env: AWS_SRC_CACHE (default ~/.cache/tempolang-aws-src: one download a
# source run).
set -eu
R=tempoxyz/tempo-multi-region-benchmark
run=${1:?usage: aws_snapshot_src.sh RUN_DIR}
m=$(ls "$run"/chain-identity/block-snapshots_*_state-snapshot-cache.json 2> /dev/null | head -n 1)
[ -n "$m" ] || { echo "aws_snapshot_src: no snapshot marker in $run/chain-identity" >&2; exit 1; }
bid=$(jq -r '.benchmark_id // empty' "$m")
src=$(echo "$bid" | sed -n 's/^bench-e2e-multi-region-\([0-9][0-9]*\)-[0-9]*$/\1/p')
[ -n "$src" ] || { echo "aws_snapshot_src: marker benchmark_id '$bid' names no run" >&2; exit 1; }
out=$run/chain-identity/snapshot-source
files="genesis.json validators seed state_root"
have() { for f in $files; do [ -s "$1/$f" ] || return 1; done; }
if have "$out" && [ "$(cat "$out/run" 2> /dev/null)" = "$src" ]; then
  echo "aws_snapshot_src: $(basename "$run"): snapshot built by run $src, import state root $(cat "$out/state_root") (cached)"; exit 0
fi
c=${AWS_SRC_CACHE:-$HOME/.cache/tempolang-aws-src}/$src
if ! have "$c"; then
  mkdir -p "$c"; rm -rf "$c/x" "$c/a.zip"
  id=$(gh api "repos/$R/actions/runs/$src/artifacts" -q '.artifacts[] | select(.name == "tempo-bench-e2e-multi-region-results") | .id' | head -n 1)
  [ -n "$id" ] || { echo "aws_snapshot_src: run $src has no results artifact (expired?)" >&2; exit 1; }
  i=0
  until gh api "repos/$R/actions/artifacts/$id/zip" > "$c/a.zip" &&
    unzip -q -o "$c/a.zip" genesis.json '*terraform-outputs.json' 'cloud-artifacts/*/state-snapshot-builder/state-bloat-restore.log' -d "$c/x"; do
    i=$((i + 1)); [ $i -lt 3 ] || { echo "aws_snapshot_src: download of run $src failed" >&2; exit 1; }
  done
  log=$(ls "$c"/x/cloud-artifacts/*/state-snapshot-builder/state-bloat-restore.log | head -n 1)
  root=$(sed 's/\x1b\[[0-9;]*m//g' "$log" | sed -n 's/.*Binary state dump loaded.*state_root=\(0x[0-9a-f]*\).*/\1/p; s/^import blocks=.* root=\(0x[0-9a-f]*\).*/\1/p' | tail -n 1)
  [ -n "$root" ] || { echo "aws_snapshot_src: run $src's builder log names no import state root" >&2; exit 1; }
  seed=$(cat "$c"/x/terraform-outputs.json "$c"/x/cloud-artifacts/terraform-outputs.json 2> /dev/null | jq -r '.benchmark_config.value.seed // empty' | head -n 1)
  vals=$(gh run view "$src" -R "$R" --log 2> /dev/null | sed -n 's/.*Validators: \([0-9.:,]*\).*/\1/p' | head -n 1)
  [ -n "$vals" ] || { echo "aws_snapshot_src: run $src's log names no validators" >&2; exit 1; }
  cp "$c/x/genesis.json" "$c/genesis.json"; echo "$root" > "$c/state_root"; echo "${seed:-42}" > "$c/seed"; echo "$vals" > "$c/validators"
  rm -rf "$c/x" "$c/a.zip"
fi
mkdir -p "$out"; for f in $files; do cp "$c/$f" "$out/"; done; echo "$src" > "$out/run"
echo "aws_snapshot_src: $(basename "$run"): snapshot built by run $src (validators $(cat "$out/validators")), import state root $(cat "$out/state_root")"

#!/bin/sh
# Real one-worker HTTP regression: successful fresh hash, forced full shed,
# batches, malformed/mixed calls, no-id requests, keepalive/pipeline, unhold.
# The fixture's Rust answers supply independent expected transaction hashes.
# usage: tests/node/rpc_front/run.sh <tlc>
set -eu
TLC=$1
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
DRIVER=src-tl/drivers/rpc_front_check.tl sh scripts/node-witness/build-valrpc.sh "$TLC" "$OUT/front"
python3 tests/node/rpc_front/check.py "$OUT/front"

#!/bin/sh
# Real one-worker HTTP regression: successful fresh hash, forced full shed,
# batches, malformed/mixed calls, no-id requests, keepalive/pipeline, unhold.
# The fixture's Rust answers supply independent expected transaction hashes.
# Then mix.py: a mix of 0x76 (direct, keychain, P256, WebAuthn, bad
# signatures) and EIP-1559 transactions admitted with the front worker's
# sender answers exactly as when admission recovers every sender itself.
# Then conc.py: 128 keep-alive connections at once on two workers, each
# writing 24 pipelined single-call requests in random pieces: every answer
# right and in order on its own connection (some hand their connection to
# the validator mid-pipeline and get it back). Then hold.py: the RPC hold
# forced on over 96 connections of pipelined requests on four workers:
# nothing answered while held, the held parses reused, the connections spread
# over the workers' own listeners, every answer in order once it lifts.
# usage: tests/node/rpc_front/run.sh <tlc>
set -eu
TLC=$1
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
DRIVER=src-tl/drivers/rpc_front_check.tl sh scripts/node-witness/build-valrpc.sh "$TLC" "$OUT/front"
python3 tests/node/rpc_front/check.py "$OUT/front"
python3 tests/node/rpc_front/mix.py "$OUT/front"
python3 tests/node/rpc_front/conc.py "$OUT/front"
python3 tests/node/rpc_front/hold.py "$OUT/front"

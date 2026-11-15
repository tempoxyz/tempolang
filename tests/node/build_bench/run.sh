#!/bin/sh
# The offline block builder bench (scripts/node-build/bench.sh) at a small
# size: 600 accounts, 3 transfers each, 600 arriving before each block, one
# sender recovery worker. Every transfer must be built into a block
# (txs=1800, nothing struck or left), every block must become the tip
# (all_built=1), the recovery worker must give senders (rcw_hit > 0),
# and the full-state validator importing the built chain from genesis as a
# follower must check every block's state root (check all_ok=1).
# Then the same pipelined (PIPE=2: the selection in its own process,
# conflict groups for two TL_PAR workers executing the build), with the
# same checks.
# usage: tests/node/build_bench/run.sh <tlc>   (a stdin build0 like seed/tlc)
set -eu
TL0C=$1
export TL0C
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
o=$(W=$W ACCOUNTS=600 PER=3 FEED=600 RCW=1 CHECK=1 SIGNERS=${SIGNERS:-4} sh scripts/node-build/bench.sh 2>&1) || { echo "$o"; echo "build_bench: FAIL (bench)"; exit 1; }
echo "$o"
echo "$o" | grep -q '^RESULT blocks=[0-9]* txs=1800 .* all_built=1 .* rcw_hit=[1-9][0-9]* skip=0 cut=0 left=0$' || { echo "builder: FAIL"; fail=1; }
echo "$o" | grep -q '^RESULT check all_ok=1 blocks=[1-9]' || { echo "check: FAIL"; fail=1; }
o=$(W=$W ACCOUNTS=600 PER=3 FEED=600 RCW=1 CHECK=1 PIPE=2 PAR=2 TL_PAR_MIN=1 SIGNERS=${SIGNERS:-4} sh scripts/node-build/bench.sh 2>&1) || { echo "$o"; echo "build_bench: FAIL (pipelined bench)"; exit 1; }
echo "$o"
echo "$o" | grep -q '^RESULT pipe=2 blocks=[0-9]* txs=1800 .* all_built=1 .* rcw_hit=[1-9][0-9]* skip=0 cut=0 left=0 par_blocks=[1-9]' || { echo "pipelined builder: FAIL"; fail=1; }
echo "$o" | grep -q '^RESULT check all_ok=1 blocks=[1-9]' || { echo "pipelined check: FAIL"; fail=1; }
[ $fail = 0 ] && echo "build_bench: ok"
exit $fail

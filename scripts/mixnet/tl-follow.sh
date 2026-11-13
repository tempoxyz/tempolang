#!/bin/sh
# The tempolang node as a stateful follower of a Tempo devnet: the genesis
# alloc (src-tl/node/genesis.sh's C/B/A/S lines, without G and block 0's R)
# loads the full state (STATE_FILES=full), then scripts/node-follow/fetch-live.sh
# streams finalized blocks from FIRST with their finalization certificates
# (PRE=0: no prestate, so every state root is computed from genesis) into
# drivers/node_follow.tl, which prints one "blk N <hash> ... state=.. fin=.."
# line per block (state=ok: its own root equals the header's; fin=ok: its
# own certificate verified; fin=desc: it has none, and a later block's
# verified certificate finalized it over the parent-hash chain, so its line
# comes once that certificate arrived; fin=na: never proven, with a
# "fin_proof ... result=<why>" line).
# usage: scripts/mixnet/tl-follow.sh <genesis.json> <rpc url> [count, 0 = forever]
# env: TL_FOLLOW_BIN (a built node_follow; default: build it with STATE_FILES=full into
#      MIXNET/bin/node_follow_full), TLC (default tests/crypto/tlc.sh),
#      fetch-live.sh's POLL / BATCH
set -eu
G=$1; RPC=$2; COUNT=${3:-0}
R=$(cd "$(dirname "$0")/../.." && pwd)
MIXNET=${MIXNET:-$HOME/mixnet}
TLC=${TLC:-$R/tests/crypto/tlc.sh}; export TLC
BIN=${TL_FOLLOW_BIN:-$MIXNET/bin/node_follow_full}
if [ ! -x "$BIN" ]; then
  mkdir -p "$(dirname "$BIN")"
  (cd "$R" && STATE_FILES=full sh scripts/node-follow/build.sh "$TLC" "$BIN" >&2)
fi
EPOCH=$(jq -r .config.epochLength "$G"); export EPOCH
export PRE=0
# fetch-live.sh gives up when the RPC stays down ("rpc fins failed", as when
# a fault takes out the validator it reads), which ends the follower with
# status 0; a following run (COUNT=0) starts over until it is stopped. Each
# run rebuilds the state from genesis.
while :; do
  { sh "$R/src-tl/node/genesis.sh" "$G" "$RPC" | grep -v '^G '
    echo "E $EPOCH"
    sh "$R/scripts/node-follow/fetch-live.sh" "$RPC" 1 "$COUNT"; } | "$BIN" || exit $?
  [ "$COUNT" = 0 ] || exit 0
  echo "tl-follow: the block stream ended, starting over" >&2; sleep 5
done

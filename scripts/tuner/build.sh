#!/bin/sh
# Builds src-tl/drivers/tuner_harness.tl, the tempolang side of a tuner
# harness (docs/FUZZ.md): the node's import pipeline over the full state
# (src-tl/node/sources.sh STATE_FILES=full), as tests/node/state_full builds
# drivers/node_import.tl, with this driver in its place.
# usage: scripts/tuner/build.sh <tlc> <out binary>   (from the repository root)
set -eu
TLC=$1; OUTB=$2
S=src-tl
export STATE_FILES=full
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/lib/os.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
# shellcheck disable=SC2086
"$TLC" build0 $HEAD $CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl \
  $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/tuner_harness.tl -o "$OUTB" > /dev/null
echo "built $OUTB"

#!/bin/sh
# Builds only the node import driver of tests/node/run.sh (the prestate-trace
# vector replay: B/T/A/S/W/R lines on stdin, summary on stdout) to <out>.
# usage: tests/node/build_import.sh <tlc> <out>   (from the repository root)
set -eu
TLC=$1; O=$2
S=src-tl
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
V="$S/node/vectors.tl"
SIG="$S/node/sighash.tl $S/node/authhash.tl"
TL0C=$TLC scripts/build0.sh -o "$O" $HEAD $CRYPTO $CODEC $V $SIG $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl

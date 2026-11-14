#!/bin/sh
# Builds the live follower (drivers/node_follow.tl) with the same sources
# and seams as src-tl/node/check.sh's import driver: CRYPTO_DIR, STORE_DIR,
# EXEC_DIR, PC_FILES, STATE_FILES, HANDLER_FILES, plus FIN=1: sources.sh's
# FINS (node/fin.tl, consensus codec + verify, CRYPTO_DIR's BLS12-381).
# usage: scripts/node-follow/build.sh <tlc> <out binary>   (from the repo root)
set -eu
TLC=$1; OUTB=$2
S=src-tl
export FIN=1
. "$S/node/sources.sh" > /dev/null
# snapshots (P / U lines) need the full state
case " $ST " in *"/state_full.tl "*) SNAP=$S/node/snap.tl;; *) SNAP=$S/node/snap_stub.tl;; esac
# the JSON-RPC (node/rpc*.tl; "H <port>" / "J <request>" lines)
. "$S/node/rpc_files.sh"
RPC="$RPC_FILES $S/node/rpc_sink_none.tl"
"$TLC" build0 $S/rt.tl $S/node/hex.tl $CRYPTO $S/rlp.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl \
  $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $FINS $S/node/import.tl \
  $S/node/follow.tl $SNAP $RPC $S/drivers/node_follow.tl -o "$OUTB" > /dev/null
echo "built $OUTB"

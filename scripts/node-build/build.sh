#!/bin/sh
# Builds the offline builder bench (drivers/node_build.tl over the full-state
# validator's node/voter.tl, node/propose.tl and node/mempool.tl) into <out>.
# usage: scripts/node-build/build.sh <tlc> <out bin>   (tlc: tests/crypto/tlc.sh)
set -eu
TLC=$1; O=$2
S=src-tl
STATE_FILES=${STATE_FILES:-full}
export STATE_FILES
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/node/mempool.tl $S/node/voter.tl $S/node/propose.tl $S/node/pr_cls.tl $S/node/vpx.tl $S/node/vt_cert_none.tl $S/node/val_rpc_none.tl $S/drivers/node_build.tl -o "$O"

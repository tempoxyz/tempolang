#!/bin/sh
# Builds the offline builder bench (drivers/node_build.tl over the full-state
# validator's node/voter.tl, node/propose.tl and node/mempool.tl) into <out>.
# usage: scripts/node-build/build.sh <tlc> <out bin>   (tlc: tests/crypto/tlc.sh)
# env: STATE_FILES (default full); PIPE_PROPOSE=1 links the pipelined
# propose (node/pipe.tl, its store interface PIPE_ST, default
# node/pipe_st_full.tl, and drivers/node_build_pipe.tl: proposals through
# pp_propose when TL_PIPE=1) in place of drivers/node_build_prop.tl
set -eu
TLC=$1; O=$2
S=src-tl
STATE_FILES=${STATE_FILES:-full}
export STATE_FILES
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
NBP="$S/drivers/node_build_prop.tl"
# the store interface: the in-memory fake for STATE_FILES=full only; a disk
# store (sources.sh SF_DISK != 0) links its own pp_st_* (disk2:
# node/state_disk2.tl and state_disk2_pipe.tl; disk3:
# node/state_disk3_pipe.tl), so the fake would clash. The overlay rename
# (pp_st_rename) is node/pipe_st_sf.tl's over node/state_full.tl for full
# and disk2, disk3's own in node/state_disk3_pipe.tl.
PST=${PIPE_ST-}
[ -n "$PST" ] || [ "${SF_DISK:-0}" != 0 ] || PST="$S/node/pipe_st_full.tl"
[ "${SF_DISK:-0}" = 3 ] || PST="$PST $S/node/pipe_st_sf.tl"
[ "${PIPE_PROPOSE:-0}" = 1 ] && NBP="$S/node/pipe.tl $PST $S/drivers/node_build_pipe.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/node/mempool.tl $S/node/voter.tl $S/node/propose.tl $S/node/pre_cls.tl $S/node/pre_take.tl $S/node/vpx.tl $S/node/vt_cert_none.tl $S/node/val_rpc_none.tl $S/drivers/node_build.tl $NBP -o "$O"

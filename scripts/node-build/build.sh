#!/bin/sh
# Builds the offline builder bench (drivers/node_build.tl over the full-state
# validator's node/voter.tl, node/propose.tl and node/mempool.tl) into <out>.
# usage: scripts/node-build/build.sh <tlc> <out bin>   (tlc: tests/crypto/tlc.sh)
# env: STATE_FILES (default full; xe adds src-tl/xe/xe.files; with XE_PIPE=1
# it proposes through xe's pipeline: drivers/node_build_xe.tl); PIPE_PROPOSE=1 links the pipelined
# propose (node/pipe.tl, its store interface PIPE_ST, default
# node/pipe_st_full.tl, its xe build provider PIPE_XE, default
# node/pipe_xe_none.tl's stubs, and drivers/node_build_pipe.tl: proposals through
# pp_propose when TL_PIPE=1) in place of drivers/node_build_prop.tl
set -eu
TLC=$1; O=$2
S=src-tl
STATE_FILES=${STATE_FILES:-full}
export STATE_FILES
# JITCK_LAST: the page check (crypto/jit_bound.tl) links last
JITCK_LAST=1
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/sys.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
# disk3's speculative build child (node/state_disk3_fx.tl, which calls into
# node/propose.tl) in place of sources.sh's stubs for the store-only builds
if [ "${SF_DISK:-0}" = 3 ]; then HOOKS=$(echo " $HOOKS " | sed "s| $S/node/state_disk3_fxs.tl | $S/node/state_disk3_fx.tl |; s|^ *||; s| *$||"); fi
NBP="$S/drivers/node_build_prop.tl"
# the store interface: the in-memory fake for STATE_FILES=full only; disk3
# (sources.sh SF_DISK=3) links its own pp_st_* (node/state_disk3_pipe.tl),
# so the fake would clash. The overlay rename (pp_st_rename) is
# node/pipe_st_sf.tl's over node/state_full.tl for full, disk3's own in
# node/state_disk3_pipe.tl.
PST=${PIPE_ST-}
[ -n "$PST" ] || [ "${SF_DISK:-0}" != 0 ] || PST="$S/node/pipe_st_full.tl"
[ "${SF_DISK:-0}" = 3 ] || PST="$PST $S/node/pipe_st_sf.tl"
# PIPE_XE: node/pipe.tl's xe build provider (default node/pipe_xe_none.tl's stubs)
[ "${PIPE_PROPOSE:-0}" = 1 ] && NBP="$S/node/pipe.tl $PST ${PIPE_XE:-$S/node/pipe_xe_none.tl} $S/drivers/node_build_pipe.tl"
# XE_PIPE=1 (with STATE_FILES=xe): proposals through xe's pipeline
# (src-tl/xe/xe_pipe.tl)
[ -n "$XE_FILES" ] && [ "${XE_PIPE:-0}" = 1 ] && NBP="$S/drivers/node_build_xe.tl"
# with PIPE_PROPOSE=1 too: node/pipe.tl and xe's provider (sources.sh
# XE_PIPE_FILES), proposals through pp_propose when TL_PIPE=1 (xe_pp.tl
# xe_pp_glue); drivers/node_build_xe_pp.tl: the journal's test kill, none
[ -n "$XE_FILES" ] && [ "${XE_PIPE:-0}" = 1 ] && [ -n "$XE_PIPE_FILES" ] && NBP="$XE_PIPE_FILES $S/drivers/node_build_xe_pp.tl $S/drivers/node_build_xe.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/node/mempool.tl $S/node/voter.tl $S/node/propose.tl $S/node/admok.tl $S/node/pr_lane.tl $S/node/enc_bnd.tl $S/node/pr_hx.tl $S/node/pr_held.tl $S/node/vpx.tl $S/node/vt_cert_none.tl $S/node/val_rpc_none.tl $XE_FILES $S/drivers/node_build.tl $NBP $JITCK -o "$O"

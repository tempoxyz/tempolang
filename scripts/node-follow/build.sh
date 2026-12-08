#!/bin/sh
# Builds the live follower (drivers/node_follow.tl) with the same sources
# and seams as src-tl/node/check.sh's import driver: CRYPTO_DIR, STORE_DIR,
# EXEC_DIR, PC_FILES, STATE_FILES, HANDLER_FILES, plus FIN=1: sources.sh's
# FINS (node/fin.tl, consensus codec + verify, CRYPTO_DIR's BLS12-381).
# usage: scripts/node-follow/build.sh <tlc> <out binary>   (from the repo root)
# TL_ALIGN_FN, TL_ALIGN_LOOP, TL_TEXT_PAD reach tlc build0 through <tlc>
# (the code layout, scripts/build0.sh).
# DRIVER: another driver over the same sources in place of
# drivers/node_follow.tl (drivers/node_snapconv.tl).
set -eu
TLC=$1; OUTB=$2
S=src-tl
export FIN=1
# node/rpc_trace_state.tl (below, with the RPC) is this build's front for the
# node/iface.tl state calls, in place of node/state_api.tl
STATE_API=""
# JITCK_LAST: the page check (crypto/jit_bound.tl) links last
JITCK_LAST=1
. "$S/node/sources.sh" > /dev/null
# snapshots (P / U lines) need the full state
# and so do asynchronous state roots (D line)
# SNAP_FILES overrides them for a state backend outside src-tl (an embedder
# passing its own STATE_FILES list, such as tempoflare's store)
if [ -n "${SNAP_FILES:-}" ]; then SNAP=$SNAP_FILES; else
case " $ST " in *"/state_full.tl "*) SNAP="$S/node/snap.tl $S/store/trie_async.tl";; *) SNAP="$S/node/snap_stub.tl $S/store/trie_async_stub.tl";; esac; fi
# the JSON-RPC (node/rpc*.tl; "H <port>" / "J <request>" lines)
# follower does not run validator admission front-workers (xe_in.tl)
FW_XE_SRC=
. "$S/node/rpc_files.sh"
RPC="$RPC_FILES $S/node/rpc_sink_none.tl"
# tracing (node/rpc_trace.tl): node/rpc_trace_state.tl answers the
# node/iface.tl state calls in front of the backend's bk_state_* (per-block
# capture and replay)
RPC="$RPC $S/node/rpc_trace_state.tl $S/node/rpc_trace.tl $S/node/rpc_trace_struct.tl $S/node/rpc_trace_parity.tl $S/node/rpc_trace_call.tl"
# the build's files but its driver; none test-only (scripts/testonly.sh;
# DRIVER may name a test driver)
XE_PRE=
if [ -n "${XE_FILES:-}" ]; then
  XE_PRE="$S/node/mempool.tl $S/node/voter.tl $S/node/propose.tl $S/node/admok.tl $S/node/pr_lane.tl $S/node/enc_bnd.tl $S/node/pr_hx.tl $S/node/pr_held.tl $S/node/vpx.tl $S/node/vt_cert_none.tl $S/node/val_rpc_none.tl $S/xe/xe_in_none.tl $XE_FILES"
fi
FL="$S/rt.tl $S/lib/os.tl $S/sys.tl $S/node/hex.tl $CRYPTO $S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl
  $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $FINS $S/node/import.tl $XE_PRE $S/exec/par_ahead.tl $S/node/fpx.tl
  $S/node/follow.tl $SNAP $RPC"
. "$(dirname "$0")/../testonly.sh"
# shellcheck disable=SC2086
testonly_refuse node-follow $FL $JITCK
# shellcheck disable=SC2086
"$TLC" build0 $FL ${DRIVER:-$S/drivers/node_follow.tl} $JITCK -o "$OUTB" > /dev/null
echo "built $OUTB"

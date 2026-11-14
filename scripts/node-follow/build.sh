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
case " $ST " in *"/state_full.tl "*) RST="$S/node/rpc_state_full.tl $S/node/rpc_proof_full.tl";; *) RST="$S/node/rpc_state_sparse.tl $S/node/rpc_proof_sparse.tl";; esac
RPC="$S/node/rpc_json.tl $S/node/rpc.tl $RST $S/node/rpc_tx.tl $S/node/rpc_call.tl $S/node/rpc_fee.tl $S/node/rpc_proof.tl $S/node/rpc_filter.tl $S/node/rpc_pool.tl $S/node/rpc_access.tl $S/crypto/sha1.tl $S/node/ws.tl $S/node/rpc_ws.tl $S/node/rpc_gas.tl $S/node/rpc_http.tl"
# tracing (node/rpc_trace.tl): the state backend's definitions are renamed
# bk_state_* in staged copies and node/rpc_trace_state.tl answers the
# iface.tl state calls in front of them (per-block capture and replay)
TRS='state_begin_block|state_commit|state_abort|state_account|state_set_account|state_sload|state_sstore|state_code|state_set_code|state_config_commitment|state_set_config_commitment|state_exists|state_has_storage|state_destroy'
TD=$(mktemp -d); NH=""; i=0
for f in $HOOKS; do
  case " $ST " in
    *" $f "*) i=$((i + 1)); sed -E "s/\b($TRS)\b/bk_\1/g" "$f" > "$TD/$i-$(basename "$f")"; NH="$NH $TD/$i-$(basename "$f")";;
    *) NH="$NH $f";;
  esac
done
HOOKS=$NH
RPC="$RPC $S/node/rpc_trace_state.tl $S/node/rpc_trace.tl $S/node/rpc_trace_struct.tl $S/node/rpc_trace_parity.tl"
"$TLC" build0 $S/rt.tl $S/node/hex.tl $CRYPTO $S/rlp.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl \
  $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $FINS $S/node/import.tl \
  $S/node/follow.tl $SNAP $RPC $S/drivers/node_follow.tl -o "$OUTB" > /dev/null
echo "built $OUTB"

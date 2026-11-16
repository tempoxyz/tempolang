#!/bin/sh
# Builds the full-state voting validator: drivers/sx_validator.tl's networking
# and consensus (src-tl/tests/sx_validator.files without the stub hooks) over
# the node (node/voter.tl, node/propose.tl, full state from genesis:
# sources.sh STATE_FILES=full), joined by node/val_glue.tl. voter.tl's and
# propose.tl's hooks are linked from staged copies renamed vt_node_* (the
# glue's node_* wrap them with the fetching, broadcasting and printing the
# validator needs). node/fin.tl, node/follow.tl and node/snap.tl give the
# glue's node_stop the follower's snapshot format and network identities.
# usage: scripts/node-devnet/build-validator.sh <tlc build0 reading stdin, e.g. seed/tlc> <out bin>   (from the repository root)
# env: as src-tl/node/sources.sh (CRYPTO_DIR, STORE_DIR, EXEC_DIR, ...)
set -eu
TLC=$1; O=$2
S=src-tl
export STATE_FILES=full
. "$S/node/sources.sh" > /dev/null
# the follower's JSON-RPC ("H <port>" on the node input; node/val_rpc.tl
# joins it to the validator: its pool feeds the mempool, committed blocks
# move its head)
. "$S/node/rpc_files.sh"
RPC="$RPC_FILES $S/node/rpc_trace_none.tl $S/node/val_rpc.tl"
# devp2p to tempo nodes ("D" lines: net/dpeers.tl, when this tree has it),
# less what the node links already
DP=""
[ -f "$S/net/dpeers.tl" ] && for x in crypto/hmac_sha256.tl crypto/aes.tl crypto/aes_ctr.tl crypto/keccak_stream.tl crypto/secp256k1_sign.tl crypto/secp256k1_ecdh.tl \
  net/ecies.tl net/rlpx.tl net/snappy.tl net/forkid.tl net/devp2p.tl net/dpeers.tl; do
  case " $CRYPTO " in *"/$(basename "$x") "*) continue;; esac
  DP="$DP $S/$x"
done
SD2=$(mktemp -d)
for f in voter propose; do
  sed 's/\bnode_\(block\|verify\|certify\|finalized\|propose\)\b/vt_node_\1/g' "$S/node/$f.tl" > "$SD2/$f.tl"
done
HEAD="$S/rt.tl $S/sys.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
NODE="$CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/node/mempool.tl $SD2/voter.tl $SD2/propose.tl $S/node/vt_cert_none.tl"
# the validator's list, minus what the node already links and the stub hooks
SX=""
for x in $(cat "$S/tests/sx_validator.files"); do
  case "$x" in rt.tl|sys.tl|rlp.tl|consensus/hooks_stub.tl) continue;; esac
  case " $NODE " in *" $S/$x "*) continue;; esac
  # crypto files exec (or CRYPTO_DIR) already links under another path
  case "$x" in crypto/*) case " $NODE " in *"/$(basename "$x") "*) continue;; esac;; esac
  SX="$SX $S/$x"
done
# The validator's names that the node's also define (exec/state.tl's sx_*,
# node/pc.tl's np_*, node/pc_nonce.tl's nc_init, node/pc_vc.tl's vc_init)
# are renamed on the validator's side.
REN='s/\bsx_\(init\|slot\|n\|gen\)\b/sxv_\1/g; s/\bnp_\(init\|out\)\b/npv_\1/g; s/\bnc_init\b/ncv_init/g; s/\bvc_init\b/vcv_init/g'
# each file, a newline and the 0x1c separator that scopes priv items
# (scripts/test.sh). Whole-line comments are emptied (line numbers stay) so
# the validator's source stays under tlc's MAX_SRC.
NC='s|^[[:space:]]*//.*$||'
# node/import.tl's hand-back region (TL_PX_HAND, the follower's only) goes
# for node/px_hand_none.tl's stand-ins, also for tl0c's token cap.
PXH='/^\/\/ px_hand:begin/'
{ for x in $HEAD $NODE; do
    case "$x" in
      */node/import.tl) sed -e "$PXH r $S/node/px_hand_none.tl" -e "$PXH,/^\/\/ px_hand:end/d" -e "$NC" "$x";;
      *) sed "$NC" "$x";;
    esac
    printf '\n\034'
  done
  for x in $SX $S/consensus/outcome.tl $S/consensus/vcfg.tl; do sed "$NC; $REN" "$x"; printf '\n\034'; done
  for x in $S/crypto/chacha_jit.tl $S/node/fin.tl $S/node/follow.tl $S/node/snap.tl $S/node/vpx.tl $RPC $DP; do sed "$NC" "$x"; printf '\n\034'; done
  sed "$NC; $REN" "$S/node/val_glue.tl"; printf '\n\034'; } > "$SD2/all.tl"
[ -n "${KEEP_SRC:-}" ] && cp "$SD2/all.tl" "$KEEP_SRC"
# comment-only lines go blank (line numbers kept) to stay under MAX_SRC
# into a file of this build's own, renamed over O: builds of the same O at
# once (validators of one devnet starting together) never write one file
sed 's|^[[:space:]]*//.*$||' "$SD2/all.tl" | "$TLC" build0 > "$O.tmp.$$"
chmod +x "$O.tmp.$$"; mv "$O.tmp.$$" "$O"
[ -n "${KEEP_SRC:-}" ] && cp "$SD2/all.tl" "$KEEP_SRC"; rm -rf "$SD2"

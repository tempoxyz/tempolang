# Source selection shared by check.sh and the other node build scripts.
# Sourced with S=src-tl set; sets CRYPTO, TRIE, EXEC, HOOKS, FINS.
# Inputs (env): CRYPTO_DIR, STORE_DIR, EXEC_DIR, PC_FILES, STATE_FILES,
# HANDLER_FILES, FIN (1: also sets FINS, the finalization-certificate
# files). Needs tl0 with the 16 GiB arena.
C=${CRYPTO_DIR:-$S/crypto}
T=${STORE_DIR:-$S/store}
# BLS12-381 MinSig files, in link order, for FIN=1 (see the end).
FIN_BLS="bls12381_consts bls12381_h2c_consts bls12381_fp bls12381_fpmul jit_map bls12381_jit bls12381_tower bls12381_curve bls12381_codec bls12381_pairing bls12381_h2c bls12381_fr"
if [ -f "$C/hooks.tl" ]; then
  CRYPTO="$C/keccak.tl $C/keccak_f.tl $C/sha256.tl $C/secp256k1.tl $C/ecrecover.tl"
  if [ -f "$C/p256.tl" ]; then CRYPTO="$CRYPTO $C/p256.tl"; fi
  if [ -f "$C/webauthn.tl" ]; then CRYPTO="$CRYPTO $C/webauthn.tl"; fi
  # ed25519 (Validator Config V2 signatures, node/pc_vc2.tl)
  if [ -f "$C/ed25519.tl" ]; then CRYPTO="$CRYPTO $C/sha512.tl $C/ed25519.tl"; fi
  CRYPTO="$CRYPTO $C/hooks.tl"
  # Generated x86-64 keccak-f[1600] and sha256 (crypto/hash_jit.tl's
  # hash_use_jit, which the node drivers call at start-up).
  if [ -f "$C/hash_jit.tl" ]; then CRYPTO="$CRYPTO $C/jit_map.tl $C/x86_jit.tl $C/keccak_jit.tl $C/sha256_shani.tl $C/hash_jit.tl"; fi
  grep -q '^fn p256_verify' $CRYPTO || CRYPTO="$CRYPTO $S/node/crypto_stub_p256.tl"
  echo "crypto: $C"
else
  CRYPTO="$S/node/keccak.tl $S/node/crypto_stub.tl $S/node/crypto_stub_p256.tl"
  HJ=$(mktemp -d); echo 'fn hash_use_jit() -> u64 { return 0; }' > "$HJ/hash_jit_stub.tl"
  CRYPTO="$CRYPTO $HJ/hash_jit_stub.tl"
  echo "crypto: stubs"
fi
if [ -f "$T/trie_iface.tl" ]; then
  # RLP is the shared src-tl/rlp.tl, which the codec list links (node builds
  # name "$S/rlp.tl $S/node/rlp.tl").
  TRIE="$T/mpt.tl $T/trie_iface.tl"
  # older tl-store trees carry their own keccak.tl (main: crypto/keccak.tl in CRYPTO)
  if [ -f "$T/keccak.tl" ]; then TRIE="$T/keccak.tl $TRIE"; fi
  echo "tries: $T"
else
  TRIE="$S/node/iface_trie.tl"; echo "tries: stubs"
fi
X=${EXEC_DIR:-$S/exec}
if [ -f "$X/node_adapter.tl" ]; then
  # tl-exec's build.d lists, paths relative to its worktree root, minus what
  # the node build brings itself (runtime, its hook stubs, test drivers).
  # Crypto files the node build lacks (bn254, bls, ...) come from exec's own
  # tree (the version its callers were written against), else CRYPTO_DIR; tl-store files it lists replace the same files in TRIE, and its
  # exec/root.tl maps st_keccak256, so store/keccak.tl goes too.
  XR=$(cd "$X/../.." && pwd)
  EXEC=""
  for f in $(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' $X/build.d/*.list | grep -v 'rt.tl\|tempo_iface_stub\|exec/json.tl\|statetest.tl'); do
    case "$f" in
      src-tl/crypto/*)
        b=$(basename "$f")
        case " $CRYPTO " in *"/$b "*) ;; *) if [ -f "$XR/$f" ]; then EXEC="$EXEC $XR/$f"; else EXEC="$EXEC $C/$b"; fi;; esac;;
      src-tl/rlp.tl|src-tl/store/rlp.tl) ;;   # shared src-tl/rlp.tl comes with the codec
      src-tl/lib/mem.tl) ;;   # so does src-tl/lib/mem.tl (the codec list links it)
      src-tl/store/*|src-tl/lib/*)  # the tree's own store/lib (main) over exec's copies
        if [ -f "$S/${f#src-tl/}" ]; then EXEC="$EXEC $S/${f#src-tl/}"; else EXEC="$EXEC $XR/$f"; fi;;
      *) EXEC="$EXEC $XR/$f";;
    esac
  done
  EXEC="$EXEC $X/node_adapter.tl"; echo "exec: $X"
  # FIN=1 (the live follower): exec's copies of the BLS12-381 files are
  # replaced by CRYPTO_DIR's (fin.tl needs its line-table API, and each file
  # is linked once).
  if [ "${FIN:-0}" = 1 ]; then
    NE=""
    for f in $EXEC; do
      b=$(basename "$f" .tl)
      case " $FIN_BLS " in *" $b "*) NE="$NE $C/$b.tl";; *) NE="$NE $f";; esac
    done
    EXEC=$NE
    # exec's pc_bls.tl still names the limb width LW (CRYPTO_DIR: BFP_LW).
    if grep -q '^const BFP_LW' "$C/bls12381_fp.tl" && ! grep -q '^const LW\b' $EXEC && grep -qw LW $EXEC; then
      FD=$(mktemp -d); sed -n 's/^const BFP_LW\b/const LW/p' "$C/bls12381_fp.tl" > "$FD/fin_lw.tl"
      EXEC="$EXEC $FD/fin_lw.tl"
    fi
  fi
  # Older bls12381_fp.tl (exec's tree before the crypto rename to bfp_pl)
  # declares a global pl that collides with the node codec's pool array pl;
  # link renamed copies (pl -> bls_pl) staged in a temp dir.
  case " $EXEC " in *"/bls12381_"*)
    BD=""; NE=""
    for f in $EXEC; do
      case "$f" in */bls12381_*)
        if grep -q '^var pl\b' "$f"; then
          [ -n "$BD" ] || BD=$(mktemp -d)
          sed 's/\bpl\b/bls_pl/g' "$f" > "$BD/$(basename "$f")"; NE="$NE $BD/$(basename "$f")"
        else NE="$NE $f"; fi;;
      *) NE="$NE $f";; esac
    done
    EXEC=$NE;;
  esac
  case " $EXEC " in *"/store/"*) TRIE=$(echo " $TRIE " | sed "s| $T/keccak.tl | |");; esac
  for f in $TRIE; do
    case " $EXEC " in *"/store/$(basename "$f") "*|*"/src-tl/$(basename "$f") "*) TRIE=$(echo " $TRIE " | sed "s| $f | |");; esac
  done
else
  EXEC="$S/node/iface_exec_stub.tl"; echo "exec: stubs"
fi
if [ -z "${PC_FILES+x}" ] && [ -f "$S/node/pc.tl" ] && [ -f "$X/node_adapter.tl" ]; then PC_FILES="$S/node/pc*.tl"; fi
PC=${PC_FILES:-$S/node/iface_pc_stub.tl}
# pc_dex.tl owns its price binding. The default pc*.tl glob also includes
# pc_lg.tl and pc_lg_dex_price_kernel.tl. Keep those dependencies when a
# caller supplies explicit PC_FILES containing DEX but omitting the runtime/core.
DEX_MODULES=""
for f in $PC; do
  case "$f" in */pc_dex.tl)
    for module in pc_lg pc_lg_dex_price_kernel; do
      found=0
      for linked in $PC; do case "$linked" in */$module.tl) found=1 ;; esac; done
      [ "$found" = 1 ] || DEX_MODULES="$DEX_MODULES $S/node/$module.tl"
    done ;;
  esac
done
PC="$PC$DEX_MODULES"
# State: witness-backed sparse MPT (eth_getProof W lines) over the A/S
# prestate table; STATE_FILES=src-tl/node/state_vec.tl for the old table.
# STATE_FILES=full: the stateful node (node/state_full.tl over tl-store's
# state.tl and mpt_mem.tl from STORE_DIR): full state from genesis, no
# prestate or witness lines after it.
if [ "${STATE_FILES:-}" = full ]; then
  STATE_FILES="$T/mpt_mem.tl $T/state.tl"
  if [ -f "$T/drivers/state_kv_stub.tl" ]; then STATE_FILES="$STATE_FILES $T/drivers/state_kv_stub.tl"; fi
  # state_full.tl's bk_state_begin_block stacks pending blocks on tl-store's
  # st_begin_one, and its bk_state_commit files the block's records (for
  # older-block proofs) around st_commit_one.
  STATE_FILES="$STATE_FILES $S/node/state_full.tl"
  # sb_store_load (the node input's F line of a file that is no
  # state-bloat dump): node/store_load.tl over the disk engine (store/eng.tl)
  # when this tree has both; STORE_ENGINE=stub links it over the TEST-ONLY
  # in-memory engine stub (store/drivers/eng_mem_stub.tl; it needs
  # store/state_root.tl, which the validator's list links) instead; else a
  # stub loader (SB_E_FORMAT)
  if [ -f "$S/node/store_load.tl" ] && [ -f "$T/eng.tl" ]; then
    STATE_FILES="$STATE_FILES $T/eng.tl $S/node/store_load.tl"
  elif [ -f "$S/node/store_load.tl" ] && [ "${STORE_ENGINE:-}" = stub ]; then
    STATE_FILES="$STATE_FILES $T/drivers/eng_mem_stub.tl $S/node/store_load.tl"
  else
    STATE_FILES="$STATE_FILES $S/node/store_load_stub.tl"
  fi
  SD=$(mktemp -d)
  # sf_exec_full (state_full.tl calls it before each block): tells tl-exec it
  # runs on the full state (na_full_state: absent accounts are known absent)
  # when the exec seam has the flag; a no-op otherwise.
  if [ -f "$X/node_adapter.tl" ] && grep -q '^var na_full_state' "$X/node_adapter.tl"; then
    echo 'fn sf_exec_full() -> u64 { na_full_state = 1; return 0; }' > "$SD/sf_exec.tl"
  else
    echo 'fn sf_exec_full() -> u64 { return 0; }' > "$SD/sf_exec.tl"
  fi
  STATE_FILES="$STATE_FILES $SD/sf_exec.tl"
fi
ST=${STATE_FILES:-$S/node/witness.tl $S/node/state_store.tl}
# handler.tl and pc*.tl run on tl-exec, so a stub-exec build leaves them out.
if [ -z "${HANDLER_FILES+x}" ] && [ -f "$S/node/handler.tl" ] && [ -f "$X/node_adapter.tl" ]; then HANDLER_FILES="$S/node/handler.tl $S/node/handler_key.tl $S/node/handler_fee.tl $S/node/handler_par.tl $S/node/handler_par_tail.tl"; fi
# The T15 boundary DKG check (node/dkg.tl) needs ed25519 and the BLS12-381
# files exec links; without them node/dkg_stub.tl answers unavailable.
DKG="$S/node/dkg_stub.tl"
case " $EXEC " in *"/bls12381_pairing.tl "*)
  if [ -f "$C/ed25519.tl" ] && [ -f "$C/sha512.tl" ]; then
    DKG="$S/node/dkg.tl"
    case " $CRYPTO $EXEC " in *"/sha512.tl "*) ;; *) DKG="$C/sha512.tl $DKG";; esac
    case " $CRYPTO $EXEC " in *"/ed25519.tl "*) ;; *) DKG="$C/ed25519.tl $DKG";; esac
    DKG=$(echo "$DKG" | sed "s|$C/ed25519.tl $C/sha512.tl|$C/sha512.tl $C/ed25519.tl|")
  fi;;
esac
# The node/iface.tl state calls: node/state_api.tl forwards them to the
# backend's bk_state_* (every backend above defines those, none state_*).
# It links ahead of the precompiles and exec so the forwarders inline. A
# build with its own front sets STATE_API (scripts/node-follow/build.sh sets
# it empty: node/rpc_trace_state.tl answers them).
STATE_API=${STATE_API-$S/node/state_api.tl}
HOOKS="$STATE_API $PC $ST $EXEC ${HANDLER_FILES:-} $DKG"
# FIN=1: node/fin.tl (finalization certificates, network identity) over
# consensus/codec.tl + verify.tl and CRYPTO_DIR's BLS files; FINS links
# after HOOKS (exec, when it lists them, already carries the BLS files).
FINS=""
if [ "${FIN:-0}" = 1 ]; then
  case " $CRYPTO $EXEC " in *"/sha256.tl "*) ;; *) FINS="$C/sha256.tl";; esac
  case " $EXEC " in *"/bls12381_pairing.tl "*) ;; *) for b in $FIN_BLS; do case " $CRYPTO $FINS " in *"/$b.tl "*) ;; *) FINS="$FINS $C/$b.tl";; esac; done;; esac
  FINS="$FINS $S/consensus/vote.tl $S/consensus/codec.tl $S/consensus/verify.tl $S/node/fin.tl"
fi

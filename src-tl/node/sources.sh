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
# STATE_FILES=disk: the same stateful node over a tempolang datadir v1
# store (node/state_disk.tl over store/eng.tl): tl-store's tables are a
# cache over the store that the node input's F line opens, not the whole
# state (design: STATE_DISK.md, thread a2afb516).
# STATE_FILES=disk2: the same over datadir v2 (node/state_disk2.tl over
# store/v2.tl; docs/DISK_NODE.md). Its files link only into disk2 builds.
SF_DISK=0
if [ "${STATE_FILES:-}" = disk ]; then SF_DISK=1; STATE_FILES=full; fi
if [ "${STATE_FILES:-}" = disk2 ]; then SF_DISK=2; STATE_FILES=full; fi
# STATE_FILES=disk3: the backend at layer 2 (node/state_disk3.tl over the
# record table store/v3_rt.tl and datadir v2; docs/engine/disk3.md): its
# own bk_state_*, roots and overlays, so neither store/state.tl,
# node/state_full.tl nor store/mpt_mem.tl. Its files link only into disk3
# builds: with them the cold-read prefetch (store/uring.tl and
# v2_file_batch.tl's batched page reads, store/v3_pf.tl, the key derivation
# node/state_disk3_pf.tl and the backend side node/state_disk3_pfb.tl; the
# transaction fields, node/state_disk3_pftx.tl, link with the handler).
if [ "${STATE_FILES:-}" = disk3 ]; then
  SF_DISK=3
  SD3=$(mktemp -d)
  if [ -f "$X/node_adapter.tl" ] && grep -q '^var na_full_state' "$X/node_adapter.tl"; then
    echo 'fn sf_exec_full() -> u64 { na_full_state = 1; return 0; }' > "$SD3/sf_exec.tl"
  else
    echo 'fn sf_exec_full() -> u64 { return 0; }' > "$SD3/sf_exec.tl"
  fi
  STATE_FILES="$T/pages.tl $T/v2_index.tl $T/v2.tl $T/v2_root.tl $T/v2_delta.tl $T/v2_wal.tl $T/v2_merge.tl $T/v2_file.tl $T/v2_wal_file.tl $T/uring.tl $T/v2_file_batch.tl $T/v3_pf.tl $T/v3_rt.tl $T/r3_sys.tl $T/r3.tl $T/v3_r3p.tl $S/node/state_disk3.tl $S/node/state_disk3_pf.tl $S/node/state_disk3_pfb.tl $S/node/state_disk3_r3.tl $S/node/state_disk3_pipe.tl $S/node/state_disk2_rd.tl $S/node/state_disk3_rd.tl $S/node/state_disk3_hot.tl $S/node/state_disk3_stub.tl $SD3/sf_exec.tl"
fi
if [ "${STATE_FILES:-}" = full ]; then
  STATE_FILES="$T/mpt_mem.tl $T/state.tl"
  if [ "$SF_DISK" = 0 ] && [ -f "$T/drivers/state_kv_stub.tl" ]; then STATE_FILES="$STATE_FILES $T/drivers/state_kv_stub.tl"; fi
  # state_full.tl's bk_state_begin_block stacks pending blocks on tl-store's
  # st_begin_one, and its bk_state_commit files the block's records (for
  # older-block proofs) around st_commit_one.
  STATE_FILES="$STATE_FILES $S/node/state_full.tl"
  # STATE_FILES=disk2 answers bk_state_has_storage itself (node/state_disk2.tl:
  # a storage check needs no raw slot keys, so a datadir without slot
  # preimages answers it from the store); state_full.tl's walk is linked as
  # sf_has_storage_tab in a staged copy. Other builds link state_full.tl as is.
  if [ "$SF_DISK" = 2 ]; then
    HS=$(mktemp -d)
    sed 's/^fn bk_state_has_storage(/fn sf_has_storage_tab(/' "$S/node/state_full.tl" > "$HS/state_full.tl"
    STATE_FILES="$T/mpt_mem.tl $T/state.tl $HS/state_full.tl"
  fi
  # sb_store_load (the node input's F line of a file that is no
  # state-bloat dump): node/store_load.tl over the disk engine (store/eng.tl
  # over kv.tl and trie_db.tl, on a file: store/eng_file.tl) only with
  # STORE_LOAD=1 (tests/store/build_store_load.sh): the node does not link
  # the engine yet, so datadir v1 is opt-in (scripts/harness/tl-datadir,
  # TL_DATADIR_V1=1); else a stub loader (SB_E_FORMAT). STATE_FILES=disk
  # links the engine and node/state_disk.tl (its own sb_store_load) in
  # place of either, whatever STORE_LOAD says.
  if [ "$SF_DISK" = 1 ]; then
    # store/uring.tl (io_uring batched page reads, pread fallback) and its
    # filedisk glue (sd_get_batch) link only into disk builds.
    STATE_FILES="$STATE_FILES $T/kv_rng.tl $T/filedisk.tl $T/uring.tl $T/filedisk_batch.tl $T/kv.tl $T/trie_db.tl $T/eng.tl $T/eng_layers.tl $T/eng_file.tl $T/warm.tl $S/node/state_disk.tl"
  elif [ "$SF_DISK" = 2 ]; then
    STATE_FILES="$STATE_FILES $T/pages.tl $T/v2_index.tl $T/v2.tl $T/v2_root.tl $T/v2_delta.tl $T/v2_wal.tl $T/v2_merge.tl $T/v2_file.tl $T/v2_wal_file.tl $S/node/state_disk2.tl $S/node/state_disk2_kept.tl $S/node/state_disk2_ev.tl $S/node/state_disk2_rd.tl $S/node/state_disk2_hot.tl $S/node/sealer2.tl $S/node/state_disk2_pipe.tl"
  elif [ "${STORE_LOAD:-}" = 1 ] && [ -f "$S/node/store_load.tl" ] && [ -f "$T/eng.tl" ]; then
    STATE_FILES="$STATE_FILES $T/kv_rng.tl $T/filedisk.tl $T/kv.tl $T/trie_db.tl $T/eng.tl $T/eng_layers.tl $T/eng_file.tl $S/node/store_load.tl"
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
# STATE_FILES=disk2 and disk3: store/mpt.tl (from EXEC or TRIE) links ahead of the
# state files, so its span accessors mpt_sl and mpt_slw, which the store's
# hot paths (pages.tl, v2*.tl, state.tl) call, inline there (tl0c inlines
# a function only into callers after it). Other builds keep their order.
if [ "$SF_DISK" = 2 ] || [ "$SF_DISK" = 3 ]; then
  MPT=""
  for f in $EXEC $TRIE; do case "$f" in */store/mpt.tl) MPT=$f;; esac; done
  if [ -n "$MPT" ]; then
    EXEC=$(echo " $EXEC " | sed "s| $MPT | |; s|^ *||; s| *$||")
    TRIE=$(echo " $TRIE " | sed "s| $MPT | |; s|^ *||; s| *$||")
    ST="$MPT $ST"
  fi
fi
# handler.tl and pc*.tl run on tl-exec, so a stub-exec build leaves them out.
# node/handler_ft.tl: the handler's fast lanes; HD_FT=0 links a copy with
# them off (the generic path only: tests/node/ft/run.sh's importer).
if [ -z "${HANDLER_FILES+x}" ] && [ -f "$S/node/handler.tl" ] && [ -f "$X/node_adapter.tl" ]; then
  FT="$S/node/handler_ft.tl"
  if [ "${HD_FT:-1}" = 0 ]; then FTD=$(mktemp -d); sed 's/^const HD_FT = 1;/const HD_FT = 0;/' "$FT" > "$FTD/handler_ft.tl"; FT="$FTD/handler_ft.tl"; fi
  HANDLER_FILES="$S/node/handler.tl $S/node/handler_key.tl $S/node/handler_fee.tl $FT $S/node/handler_par.tl $S/node/handler_par_tail.tl"
fi
# disk3's prefetch reads transaction fields as the handler does
# (node/state_disk3_pftx.tl); without the handler, node/state_disk3_pfb.tl
# derives nothing from them (node/state_disk3_pfstub.tl).
if [ "$SF_DISK" = 3 ]; then
  case " ${HANDLER_FILES:-} " in
    *"/handler.tl "*) HANDLER_FILES="$HANDLER_FILES $S/node/state_disk3_pftx.tl";;
    *) HANDLER_FILES="${HANDLER_FILES:-} $S/node/state_disk3_pfstub.tl";;
  esac
fi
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
# node/sel_seen.tl: the validator's expiring-nonce marks (node/handler.tl
# records them, node/propose.tl pr_seen reads them); off, so a no-op, in
# every process but a validator's consensus process (node/spv.tl).
HOOKS="$STATE_API $PC $ST $EXEC ${HANDLER_FILES:-} $S/node/sel_seen.tl $DKG"
# FIN=1: node/fin.tl (finalization certificates, network identity) over
# consensus/codec.tl + verify.tl and CRYPTO_DIR's BLS files; FINS links
# after HOOKS (exec, when it lists them, already carries the BLS files).
FINS=""
if [ "${FIN:-0}" = 1 ]; then
  case " $CRYPTO $EXEC " in *"/sha256.tl "*) ;; *) FINS="$C/sha256.tl";; esac
  case " $EXEC " in *"/bls12381_pairing.tl "*) ;; *) for b in $FIN_BLS; do case " $CRYPTO $FINS " in *"/$b.tl "*) ;; *) FINS="$FINS $C/$b.tl";; esac; done;; esac
  FINS="$FINS $S/consensus/vote.tl $S/consensus/codec.tl $S/consensus/verify.tl $S/node/fin.tl"
fi

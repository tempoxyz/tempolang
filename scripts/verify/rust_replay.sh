#!/bin/bash
# rust_replay.sh: Rust tempo (tempo-reth) re-executes a tempolang chain block
# by block from the state the tempolang run started on, every block checked by
# Rust: header against its parent (hash link, number, timestamp, gas limit,
# base fee), body against header (tx root), every sender recovered from its
# signature, execution, then gas used, receipts root and logs bloom, and the
# state root, each block on its own (one RLP file per block, so tempo-reth
# import's pipeline runs once per block and its merkle stage checks every
# block's state root, not only a batch's last).
#
#   bash scripts/verify/rust_replay.sh run CHAIN GENESIS OUT
#       CHAIN    the run's block store (scripts/engine/xe_box.sh's
#                $SD/results/<tag>.store: load.sh LOAD_STORE, TLBS records)
#                or scripts/engine/xe_chain.sh's <out>.br (B/R lines)
#       GENESIS  the genesis the run's node started on: $SD/$DS/node-devnet/
#                genesis.json (load.sh regenesises its datadir copy onto it)
#       OUT      a new directory: chain/ (blocks/<n>.rlp, index.tsv),
#                import.log, result.json, summary
#   RR_INIT=genesis bash scripts/verify/rust_replay.sh run STORE GENESIS OUT
#                a bench-box devnet's chain from its localnet genesis (ab.sh)
#   bash scripts/verify/rust_replay.sh base         the cached imported
#                datadir for $DS and $RETH (below), made when missing
#   bash scripts/verify/rust_replay.sh build-main [REF] [OUT]  tempo-reth from
#                tempoxyz/tempo at REF (main) into OUT ($SD/bin/tempo-reth-<sha12>),
#                cargo build --release --bin tempo (needs cargo)
#
# Env: SD (/data/storage), DS (bloat1gf), RETH (the tempo-reth binary,
# $SD/bin/tempo-reth: stage100's release v$TEMPO_VERSION), RR_BASE (the
# imported datadir: init --chain $SD/$DS/genesis.json, then
# init-from-binary-dump of $SD/$DS/state_bloat.bin, as scripts/storage/
# import.sh does for the Rust arm; default $SD/dd/rr-<RETH's sha256 16>-$DS,
# made once per binary and dataset; RR_BASE=$SD/dd/reth-$DS reuses stage100's
# own import when RETH is the binary that made it), RR_KEEP (0: OUT/dd, the
# datadir copy the chain was imported into, is deleted at the end; 1 keeps
# it), RR_CHUNK (0: every block in its own pipeline run; N > 0: N blocks a
# file, faster, state root checked only at each file's last block; a
# divergence inside one is then found again at RR_CHUNK=0 from that file on),
# RR_BLOCKS (unset: every block the chain holds from 1; N: blocks 1..N only,
# the heights the run finalized, so blocks stored past it are not claimed; a
# chain holding fewer than N replays what it holds and result.json's blocks
# says how many), RR_INIT (dump: the default above, the dataset's dump under
# GENESIS by regenesis; genesis: a chain whose state is GENESIS's alloc alone,
# such as a bench-box devnet's (scripts/bench-box/setup.sh's WORK/localnet):
# the base is tempo-reth init --chain GENESIS, no dataset and no regenesis,
# made once per binary and GENESIS as $SD/dd/rr-<RETH's sha256 16>-gen-
# <GENESIS's sha256 16>). A CHAIN ending .br.zst or .br.gz (an AWS run's
# chain export, scripts/netbench/aws.sh) is decompressed into OUT first.
#
# Prints and writes OUT/summary:
#   rust_replay: <chain> blocks 1..N (T txs): Rust <version> accepted A of N:
#     all_ok | FIRST BAD block B (<field>: <reth's error>)
# and OUT/result.json {chain, blocks, txs, accepted, all_ok, first_bad,
# field, error, genesis_hash, block1_parent, rust_version, chain_tip_hash,
# split_checks_ok, rr_chunk, wall_s}. Exit 0 only when all_ok.
# RR_INCR=1: RETH is tempo/v1.19.0 built with scripts/verify/rr_patch/
# reth-31d05e14-incremental.patch (build-rrp below; "$RETH.rr_patch" holds the
# patch's sha256), whose import, under TEMPO_RR_INCREMENTAL=1, runs block 1's
# merkle, hashing and history stages from the base's tables instead of
# rebuilding them over the whole state. Stock reth 31d05e14 rebuilds there
# for any chain that starts at block 1 (stages/merkle.rs: from_block == 1;
# hashing_account.rs and hashing_storage.rs the same; index_account_history.rs
# and index_storage_history.rs: first_sync, genesis included): at 25 GiB
# block 1 alone took over 13 min, every replay. Execution, the EVM and the
# trie's hashing are reth's own, and every block's state root is still
# computed and checked against its header; only where the stages start from
# changes. The incremental root trusts the base's trie tables (the dump
# import writes them), so a replay with RR_INCR=1 needs its base validated for
# its GENESIS first: check-base replays block 1 with stock RR_STOCK ($SD/bin/
# tempo-reth: a full rebuild from the hashed state) and with RETH
# incrementally, both all_ok, which makes the trie tables' root the full
# rebuild's, and marks the base ($b/.rr_trie_ok-<GENESIS sha256 16>). A row so
# verified says rust_version "... + rr_patch <sha256 16>", rr_patch and
# base_trie_ok 1 in result.json. Stock 1.19.0 (RR_INCR unset) stays the
# default wherever a replay fits.
#   bash scripts/verify/rust_replay.sh build-rrp [OUT]   that binary, from
#                tempo/v1.19.0 with the patch applied to its reth checkout in
#                its own CARGO_HOME ($SD/cargo-rrp), into OUT ($SD/bin/
#                tempo-1.19.0-rrp) and OUT.rr_patch (needs cargo)
#   RR_INCR=1 bash scripts/verify/rust_replay.sh check-base CHAIN GENESIS OUT
#                the base's check above, on CHAIN's block 1 (OUT/stock, OUT/incr)
#   RR_INCR=1 bash scripts/verify/rust_replay.sh check-base --root OUT
#                the cheap check, for a base whose stock block-1 run does not
#                fit a box (75 GiB and up): rr_trie_check (scripts/verify/
#                rr_patch/rr_trie_check.rs, built by build-rrp as
#                $RETH-trie-check) reads the base read-only and (1) computes
#                the state root from its stored trie, no rebuild (every
#                stored node's hash taken as stored), against the root the
#                dump import computed whole (its log's "Binary state dump
#                loaded ... state_root"), and (2) recomputes RR_ROOT_N (256)
#                random storage leaves of the accounts with stored trie nodes
#                from the hashed state (a multiproof along each leaf's path),
#                each against the stored nodes. Both pass: the base is marked
#                base_trie_ok "root" (a full check-base marks 1). At bloat25gfz
#                both checks agreed on the same base; a leaf planted under
#                stored nodes passed (1) and was caught by (2) when sampled;
#                a changed account or a wrong root failed (1).
# RR_GEN: make_base builds the base's dump step with rr-gen (build-rrgen) instead of
# init-from-binary-dump: the same tables and log line, ~10x faster (scripts/verify/rr_gen/
# README.md); RR_GEN_ARGS passes it options (--threads N, --tmp-dir DIR). It exits 3,
# leaving the datadir as init made it, for a dump under ~200 MiB whose genesis collisions
# the import resolves by its unstable sort; make_base then runs the stock import.
#   bash scripts/verify/rust_replay.sh build-rrgen [OUT]   rr-gen into OUT ($SD/bin/
#                rr-gen-1.19.0), from tempo/v1.19.0 with scripts/verify/rr_gen/'s patch
# A replay's datadir is the base copied with cp --reflink=auto: extents shared
# copy on write where the filesystem can (XFS with reflink, btrfs), a full copy
# elsewhere.
# Block 0: the replay starts only if block 1's parent is the genesis hash
# Rust's regenesis wrote (else first_bad 1, field genesis): both nodes'
# block 0 is the chain spec's genesis header over the dump's state.
set -u
# A chain of ~1,000 blocks or more leaves Rust's datadir with more RocksDB
# files than a 1,024 soft limit, and the tip-hash read (hdr_hash) then fails
# to open the database ("Too many open files"): take the hard limit.
ulimit -n "$(ulimit -Hn)" 2> /dev/null || :
R=$(cd "$(dirname "$0")/../.." && pwd)
export SD=${SD:-/data/storage}
DS=${DS:-bloat1gf}
RETH=${RETH:-$SD/bin/tempo-reth}
cmd=${1:?usage: rust_replay.sh run CHAIN GENESIS OUT | base | check-base CHAIN GENESIS OUT | build-main [REF] [OUT] | build-rrp [OUT] | build-rrgen [OUT]}; shift
log() { echo "rust_replay $(date -u +%H:%M:%S): $*" >&2; }
die() { log "$*"; exit 1; }
bin_id() { sha256sum "$RETH" | cut -c1-16; }
PATCH=$R/scripts/verify/rr_patch/reth-31d05e14-incremental.patch
rrp_id() { sha256sum "$PATCH" | cut -c1-16; }
# RR_INCR=1 takes only a RETH built with this tree's patch
incr() { [ "${RR_INCR:-0}" = 1 ]; }
incr_check() {
  incr || return 0
  [ -f "$RETH.rr_patch" ] && [ "$(cat "$RETH.rr_patch")" = "$(sha256sum "$PATCH" | cut -d' ' -f1)" ] ||
    die "RR_INCR=1: $RETH is not built with $PATCH (build-rrp writes $RETH.rr_patch)"
}
cpb() { cp --reflink=auto -a "$1" "$2"; }
trie_mark() { echo "$1/.rr_trie_ok-$(sha256sum < "$2" | cut -c1-16)"; }
# the binary that makes bases: RETH, or under RR_INCR=1 the stock RR_STOCK (the
# patch changes no import or init path), so stock and patched replays share
# one base
base_bin() { if [ "${RR_INCR:-0}" = 1 ]; then echo "${RR_STOCK:-$SD/bin/tempo-reth}"; else echo "$RETH"; fi; }
base_dir() { echo "${RR_BASE:-$SD/dd/rr-$(sha256sum "$(base_bin)" | cut -c1-16)-$DS}"; }
# RR_INIT=genesis: the base is GENESIS alone (init, no dump)
make_gen_base() { # GENESIS
  bb=$(base_bin)
  b=${RR_BASE:-$SD/dd/rr-$(sha256sum "$bb" | cut -c1-16)-gen-$(sha256sum < "$1" | cut -c1-16)}
  [ -n "$(ls -A "$b" 2> /dev/null)" ] && [ -f "$b/.rr_ok" ] && { echo "$b"; return 0; }
  [ -x "$bb" ] || die "no tempo-reth at $bb"
  log "init $1 into $b with $("$bb" --version | head -n 1)"
  rm -rf "$b"; mkdir -p "$b"
  "$bb" init --chain "$1" --datadir "$b" > "$b.init.log" 2>&1 || { tail -5 "$b.init.log" >&2; die "init failed"; }
  touch "$b/.rr_ok"; echo "$b"
}
hdr_hash() { # datadir spec height: Rust's hash of the header it holds there
  "$RETH" db --datadir "$1" --chain "$2" --color never get static-file headers "$3" 2>> "${HDR_ERR:-/dev/null}" |
    awk '/^BlockHash/ { f = 1; next } f && /0x/ { gsub(/[" ]/, ""); print; exit }'
}

make_base() {
  b=$(base_dir); bb=$(base_bin)
  [ -n "$(ls -A "$b" 2> /dev/null)" ] && [ -f "$b/.rr_ok" ] && { echo "$b"; return 0; }
  [ -x "$bb" ] || die "no tempo-reth at $bb"
  [ -f "$SD/$DS/state_bloat.bin" ] && [ -f "$SD/$DS/genesis.json" ] || die "no dataset $SD/$DS (stage100.sh data)"
  log "importing $DS into $b with $("$bb" --version | head -n 1)"
  rm -rf "$b"; mkdir -p "$b"
  "$bb" init --chain "$SD/$DS/genesis.json" --datadir "$b" > "$b.init.log" 2>&1 || { tail -5 "$b.init.log" >&2; die "init failed"; }
  if [ -n "${RR_GEN:-}" ]; then
    # rr-gen (tempo v1.19.0's crates, parallel): the same tables and log line as init-from-binary-dump
    [ -x "$RR_GEN" ] || die "no rr-gen at $RR_GEN"
    "$RR_GEN" --chain "$SD/$DS/genesis.json" --datadir "$b" ${RR_GEN_ARGS:-} "$SD/$DS/state_bloat.bin" > "$b.dump.log" 2>&1; rc=$?
    [ $rc = 3 ] && { log "rr-gen: $(tail -n 1 "$b.dump.log"); the stock import instead"; rr_gen_stock=1; }
    [ $rc = 0 ] || [ $rc = 3 ] || { tail -5 "$b.dump.log" >&2; die "rr-gen failed"; }
  fi
  if [ -z "${RR_GEN:-}" ] || [ -n "${rr_gen_stock:-}" ]; then
    "$bb" init-from-binary-dump --chain "$SD/$DS/genesis.json" --datadir "$b" "$SD/$DS/state_bloat.bin" > "$b.dump.log" 2>&1 ||
      { tail -5 "$b.dump.log" >&2; die "init-from-binary-dump failed"; }
  fi
  touch "$b/.rr_ok"; echo "$b"
}

case $cmd in
base) incr_check; make_base ;;
check-base)
  if [ "${1:-}" = --root ]; then
    out=${2:?check-base --root OUT}
    incr || die "check-base: RR_INCR=1 with the patched RETH"
    incr_check
    tc=${RR_TRIE_CHECK:-$RETH-trie-check}
    [ -x "$tc" ] || die "check-base --root: no rr_trie_check at $tc (build-rrp)"
    [ "${RR_INIT:-dump}" != genesis ] || die "check-base --root: a dump base only (RR_INIT=genesis bases check in full)"
    b=$(make_base) || exit 1
    want=$(sed 's/\x1b\[[0-9;]*m//g' "$b.dump.log" 2> /dev/null | sed -n 's/.*Binary state dump loaded.*state_root=\(0x[0-9a-f]*\).*/\1/p' | tail -n 1)
    [ -n "$want" ] || die "check-base --root: no import root in $b.dump.log"
    mkdir -p "$out"
    seed=${RR_ROOT_SEED:-$(date +%s)}
    "$tc" "$b" "$want" "${RR_ROOT_N:-256}" "$seed" > "$out/root.log" 2>&1; rc=$?
    cat "$out/root.log" >&2
    [ $rc = 0 ] || die "check-base --root: $b failed (the base is not marked)"
    echo "root $want sample ${RR_ROOT_N:-256} seed $seed tc $(sha256sum < "$tc" | cut -c1-16) $(date -u +%FT%TZ)" > "$b/.rr_trie_root"
    echo "rust_replay: check-base --root $b: base_trie_ok=root"
    exit 0
  fi
  chain=${1:?check-base CHAIN GENESIS OUT}; gen=${2:?check-base CHAIN GENESIS OUT}; out=${3:?check-base CHAIN GENESIS OUT}
  incr || die "check-base: RR_INCR=1 with the patched RETH"
  incr_check
  stock=${RR_STOCK:-$SD/bin/tempo-reth}
  [ -x "$stock" ] && [ ! -f "$stock.rr_patch" ] || die "check-base: no stock tempo-reth at $stock (RR_STOCK)"
  b=$(make_base) || exit 1
  mkdir -p "$out"
  RETH=$stock RR_BASE=$b RR_INCR=0 RR_BLOCKS=1 bash "$0" run "$chain" "$gen" "$out/stock" > "$out/stock.log" 2>&1; sr=$?
  RR_BASE=$b RR_CHECKING=1 RR_BLOCKS=1 bash "$0" run "$chain" "$gen" "$out/incr" > "$out/incr.log" 2>&1; ir=$?
  log "check-base $b: stock $(cat "$out/stock/summary" 2> /dev/null), incremental $(cat "$out/incr/summary" 2> /dev/null)"
  [ $sr = 0 ] && [ $ir = 0 ] || die "check-base: block 1 not all_ok both ways (stock $sr, incremental $ir): the base is not marked"
  echo "stock $(sha256sum < "$stock" | cut -c1-16) rrp $(sha256sum < "$RETH" | cut -c1-16) chain $chain $(date -u +%FT%TZ)" > "$(trie_mark "$b" "$gen")"
  echo "rust_replay: check-base $b for $(basename "$gen"): base_trie_ok=1" ;;
build-rrp)
  out=${1:-$SD/bin/tempo-1.19.0-rrp}; src=$SD/src/tempo-rrp
  export CARGO_HOME=$SD/cargo-rrp
  [ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
  command -v cargo > /dev/null || die "no cargo"
  [ -d "$src/.git" ] || git clone -q --filter=blob:none https://github.com/tempoxyz/tempo "$src" || die "clone failed"
  (cd "$src" && git fetch -q --tags origin && git checkout -q -f tempo/v1.19.0) || die "no tempo/v1.19.0"
  (cd "$src" && cargo fetch --locked -q) || die "cargo fetch failed"
  rd=$(ls -d "$CARGO_HOME"/git/checkouts/reth-*/31d05e1 2> /dev/null | head -n 1)
  [ -d "$rd" ] || die "no reth 31d05e14 checkout under $CARGO_HOME"
  patch -s -p1 -R --dry-run -d "$rd" < "$PATCH" > /dev/null 2>&1 || patch -s -p1 -d "$rd" < "$PATCH" || die "patch failed in $rd"
  log "building tempo/v1.19.0 with $(basename "$PATCH")"
  (cd "$src" && CARGO_TARGET_DIR=$SD/target-tempo-rrp cargo build --locked --offline -q --release --bin tempo) || die "build failed"
  cp "$SD/target-tempo-rrp/release/tempo" "$out"; sha256sum "$PATCH" | cut -d' ' -f1 > "$out.rr_patch"
  # check-base --root's checker, an example of tempo's state-bloat crate (its read-only trie and
  # hashed-state cursors, the dump import's own key adapter)
  sb=$src/crates/state-bloat
  mkdir -p "$sb/examples"; cp "$R/scripts/verify/rr_patch/rr_trie_check.rs" "$sb/examples/rr_trie_check.rs"
  grep -q '^reth-db.workspace' "$sb/Cargo.toml" ||
    sed -i 's/^reth-trie-db.workspace = true$/reth-trie-db.workspace = true\nreth-db.workspace = true\nalloy-rlp.workspace = true\nalloy-trie.workspace = true/' "$sb/Cargo.toml"
  (cd "$src" && CARGO_TARGET_DIR=$SD/target-tempo-rrp cargo build --offline -q --release -p tempo-state-bloat --example rr_trie_check) || die "rr_trie_check build failed"
  cp "$SD/target-tempo-rrp/release/examples/rr_trie_check" "$out-trie-check"
  log "$out: $("$out" --version | head -n 1), rr_patch $(rrp_id)"
  echo "$out" ;;
build-rrgen)
  # rr-gen: init-from-binary-dump's tables built in parallel (scripts/verify/rr_gen/), an
  # example of tempo/v1.19.0's own bin crate; make_base uses it when RR_GEN names it
  out=${1:-$SD/bin/rr-gen-1.19.0}; src=$SD/src/tempo-rrgen
  command -v cargo > /dev/null || { [ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"; }
  command -v cargo > /dev/null || die "no cargo"
  [ -d "$src/.git" ] || git clone -q --filter=blob:none https://github.com/tempoxyz/tempo "$src" || die "clone failed"
  (cd "$src" && git fetch -q --tags origin && git checkout -q -f tempo/v1.19.0 && git clean -qfd bin/tempo/examples) || die "no tempo/v1.19.0"
  (cd "$src" && git apply "$R/scripts/verify/rr_gen/rr-gen-tempo-v1.19.0.patch") || die "rr-gen patch failed"
  log "building rr-gen against tempo/v1.19.0"
  (cd "$src" && CARGO_TARGET_DIR=$SD/target-tempo-rrgen cargo build -q --release -p tempo --example rr_gen) || die "build failed"
  cp "$SD/target-tempo-rrgen/release/examples/rr_gen" "$out"
  log "$out: $("$out" --help | head -n 1)"
  echo "$out" ;;
build-main)
  ref=${1:-main}; src=$SD/src/tempo-main
  command -v cargo > /dev/null || { [ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"; }
  command -v cargo > /dev/null || die "no cargo"
  [ -d "$src/.git" ] || git clone -q https://github.com/tempoxyz/tempo "$src" || die "clone failed"
  (cd "$src" && git fetch -q origin && { git checkout -q -f "origin/$ref" 2> /dev/null || git checkout -q -f "$ref"; }) || die "no ref $ref"
  sha=$(cd "$src" && git rev-parse HEAD)
  out=${2:-$SD/bin/tempo-reth-$(echo "$sha" | cut -c1-12)}
  log "building tempo $sha"
  (cd "$src" && CARGO_TARGET_DIR=$SD/target-tempo-main cargo build --locked -q --release --bin tempo) || die "build failed"
  cp "$SD/target-tempo-main/release/tempo" "$out"; echo "$sha" > "$out.commit"
  log "$out: $("$out" --version | head -n 3 | tr '\n' ' ')"
  echo "$out" ;;
run)
  chain=${1:?run CHAIN GENESIS OUT}; gen=${2:?run CHAIN GENESIS OUT}; out=${3:?run CHAIN GENESIS OUT}
  [ -s "$chain" ] || die "no chain $chain"; [ -s "$gen" ] || die "no genesis $gen"
  [ -x "$RETH" ] || die "no tempo-reth at $RETH"
  mkdir -p "$out"; t0=$(date +%s)
  case $chain in
    *.br.zst) zstd -q -d -c "$chain" > "$out/chain.br" || die "zstd -d $chain failed"; chain=$out/chain.br ;;
    *.br.gz) gzip -d -c "$chain" > "$out/chain.br" || die "gzip -d $chain failed"; chain=$out/chain.br ;;
  esac
  ver=$("$RETH" --version | sed -n 's/^Tempo Version: //p; s/^Commit SHA: /sha /p' | tr '\n' ' ' | sed 's/ $//')
  kind=--store; case $chain in *.br) kind=--br ;; esac
  rm -rf "$out/chain"
  python3 -I "$R/scripts/verify/rr_blocks.py" split $kind "$chain" "$out/chain" > "$out/split.out" 2> "$out/split.err"
  split_rc=$?
  cat "$out/split.out" "$out/split.err" >&2
  n=$(awk 'NR > 1 { m = $1 } END { print m + 0 }' "$out/chain/index.tsv" 2> /dev/null)
  [ "${n:-0}" -gt 0 ] || die "no block read from $chain ($out/split.err)"
  [ -z "${RR_BLOCKS:-}" ] || [ "$n" -le "$RR_BLOCKS" ] || n=$RR_BLOCKS
  txs=$(awk -v n="$n" 'NR > 1 && $1 <= n { s += $10 } END { print s + 0 }' "$out/chain/index.tsv")
  p1=$(awk 'NR == 2 { print $3 }' "$out/chain/index.tsv")
  tip=$(awk -v n="$n" '$1 == n { print $2 }' "$out/chain/index.tsv")
  if [ "${RR_INIT:-dump}" = genesis ]; then b=$(make_gen_base "$gen") || exit 1; else b=$(make_base) || exit 1; fi
  incr_check; rrp=; tok=0; ienv=
  if incr; then
    rrp=$(rrp_id); ver="$ver + rr_patch $rrp"; ienv=TEMPO_RR_INCREMENTAL=1
    if [ -f "$(trie_mark "$b" "$gen")" ]; then tok=1
    elif [ -f "$b/.rr_trie_root" ]; then tok='"root"'
    elif [ "${RR_CHECKING:-0}" != 1 ]; then die "RR_INCR=1: base $b is not checked for $gen (check-base)"; fi
  fi
  # Rust's block 0: regenesis onto GENESIS, as load.sh's Rust arm does. Its
  # header is GENESIS's own (state root over GENESIS's alloc). tempolang's
  # datadir builds block 0 over the init genesis's alloc with the synced
  # accounts replaced (scripts/harness/tl-datadir merged_genesis), so with
  # RR_BLOCK0=auto (the default) a chain whose block 1 does not link to
  # GENESIS's block 0 is tried again on that merged genesis ($out/merged.json:
  # GENESIS with $SD/$DS/genesis.json's alloc and GENESIS's
  # ValidatorConfigV2 account): same config, same state (regenesis syncs the
  # same account), only block 0's header state root differs. block0 in the
  # result says which one the chain links to (genesis, merged or none).
  regen() { # chain spec
    rm -rf "$dd"; cpb "$b" "$dd"; rm -f "$dd/.rr_ok" "$dd"/.rr_trie_ok-* "$dd/.rr_trie_root"
    "$RETH" regenesis --chain "$1" --datadir "$dd" --sync-validator-config-v2 --color never > "$out/regenesis.log" 2>&1 ||
      { tail -5 "$out/regenesis.log" >&2; die "regenesis failed ($out/regenesis.log)"; }
    sed -n 's/.*new_genesis_hash=\(0x[0-9a-f]*\).*/\1/p' "$out/regenesis.log" | tail -n 1
  }
  dd=$out/dd; spec=$gen; block0=genesis
  if [ "${RR_INIT:-dump}" = genesis ]; then
    rm -rf "$dd"; cpb "$b" "$dd"; rm -f "$dd/.rr_ok" "$dd"/.rr_trie_ok-*
    gh=$(hdr_hash "$dd" "$gen" 0); gh0=$gh
    [ -n "$gh" ] || die "no block 0 in $dd"
  else gh=$(regen "$gen") || exit 1; gh0=$gh; fi
  if [ "$gh" != "$p1" ] && [ "${RR_INIT:-dump}" != genesis ] && [ "${RR_BLOCK0:-auto}" = auto ] && [ -f "$SD/$DS/genesis.json" ]; then
    vc=0xcccccccc00000000000000000000000000000001
    jq -c --arg a "$vc" '.alloc | with_entries(.key |= (ascii_downcase | if startswith("0x") then . else "0x" + . end)) | {($a): .[$a]}' "$gen" > "$out/merged.vc"
    jq -c --slurpfile v "$out/merged.vc" '.alloc | with_entries(.key |= (ascii_downcase | if startswith("0x") then . else "0x" + . end)) + $v[0]' "$SD/$DS/genesis.json" > "$out/merged.alloc"
    jq --slurpfile a "$out/merged.alloc" '.alloc = $a[0]' "$gen" > "$out/merged.json"
    rm -f "$out/merged.vc" "$out/merged.alloc"
    gh=$(regen "$out/merged.json") || exit 1
    if [ "$gh" = "$p1" ]; then spec=$out/merged.json; block0=merged
      log "block 1 links to block 0 over the init alloc ($gh), not to GENESIS's ($gh0): importing on $spec"
    else gh=$gh0; regen "$gen" > /dev/null || exit 1; fi
  fi
  [ "$gh" = "$p1" ] || block0=none
  acc=0; bad=0; field=; err=; ok=0; rtip=
  if [ "$gh" != "$p1" ]; then
    bad=1; field=genesis; err="block 1's parent $p1 is not Rust's genesis $gh0 (nor the merged genesis's)"
  else
    # one file a block (RR_CHUNK=0) or RR_CHUNK blocks a file
    files=$out/files; rm -rf "$files"; mkdir -p "$files"
    if [ "${RR_CHUNK:-0}" -gt 0 ]; then
      k=1; while [ $k -le "$n" ]; do
        e=$((k + RR_CHUNK - 1)); [ $e -le "$n" ] || e=$n
        f=$files/$(printf %09d $e).rlp
        for j in $(seq $k $e); do cat "$out/chain/blocks/$(printf %09d $j).rlp"; done > "$f"
        k=$((e + 1))
      done
    else
      for j in $(seq 1 "$n"); do f=$(printf %09d "$j").rlp; ln -s "$out/chain/blocks/$f" "$files/$f"; done
    fi
    ls "$files" | sed "s|^|$files/|" > "$out/files.list"
    log "importing $n blocks ($txs txs) into Rust ($ver) from $(wc -l < "$out/files.list") files"
    # shellcheck disable=SC2046
    # shellcheck disable=SC2086
    env $ienv "$RETH" import --chain "$spec" --datadir "$dd" --fail-on-invalid-block --color never \
      $(cat "$out/files.list") > "$out/import.log" 2>&1
    rc=$?
    # the files imported in full: "Chain was fully imported" after each "Importing file i of N"
    last_ok=$(awk '/Importing file [0-9]+ of/ { for (i = 1; i <= NF; i++) if ($i == "file") cur = $(i + 1) }
      /Chain was fully imported/ { ok = cur } END { print ok + 0 }' "$out/import.log")
    if [ "${RR_CHUNK:-0}" -gt 0 ]; then
      acc=$(( last_ok * RR_CHUNK )); [ $acc -le "$n" ] || acc=$n
    else acc=$last_ok; fi
    # Rust's own hash of the last block it holds, against the chain's
    # (its errors in OUT/hdr.err: an empty hash fails the run as block_hash)
    if [ "$acc" -gt 0 ]; then HDR_ERR=$out/hdr.err rtip=$(hdr_hash "$dd" "$spec" "$acc"); fi
    if [ $rc = 0 ] && [ "$acc" = "$n" ] && [ "$rtip" = "$tip" ]; then ok=1
    elif [ $rc = 0 ] && [ "$acc" = "$n" ]; then
      bad=$n; field=block_hash; err="Rust hashes block $n $rtip, the chain $tip"
    else
      bad=$((acc + 1))
      err=$(grep -v '^ *$' "$out/import.log" | grep -iE 'error|mismatch|invalid|failed|panick' | grep -v 'fail-on-invalid' | head -n 3 | tr '\n' ' ' | cut -c1-600)
      [ -n "$err" ] || err="import exit $rc after $acc blocks (see $out/import.log)"
      lc=$(echo "$err" | tr 'A-Z' 'a-z')
      case $lc in
        *receipt*) field=receipts_root ;; *bloom*) field=logs_bloom ;; *"gas used"*|*gasused*|*gas_used*) field=gas_used ;;
        *"state root"*|*stateroot*|*state_root*) field=state_root ;;
        *"transaction root"*|*"transactions root"*|*tx_root*) field=tx_root ;; *signature*|*sender*|*recover*) field=sender_recovery ;;
        *parent*|*detached*) field=parent_hash ;;
        *nonce*|*insufficient*|*intrinsic*|*transaction*) field=tx_execution ;;
        *) field=other ;;
      esac
    fi
  fi
  [ "${RR_KEEP:-0}" = 1 ] || rm -rf "$dd"
  wall=$(( $(date +%s) - t0 ))
  esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
  printf '{"chain":"%s","blocks":%s,"txs":%s,"accepted":%s,"all_ok":%s,"first_bad":%s,"field":"%s","error":"%s","genesis_hash":"%s","block0":"%s","genesis_hash_of_GENESIS":"%s","block1_parent":"%s","rust_tip_hash":"%s","rust_version":"%s","chain_tip_hash":"%s","split_checks_ok":%s,"rr_chunk":%s,"rr_init":"%s","rr_patch":"%s","base_trie_ok":%s,"base":"%s","wall_s":%s}\n' \
    "$(esc "$chain")" "$n" "$txs" "$acc" "$([ $ok = 1 ] && echo true || echo false)" "$bad" "$field" "$(esc "$err")" \
    "$gh" "$block0" "$gh0" "$p1" "$rtip" "$(esc "$ver")" "$tip" "$([ $split_rc = 0 ] && echo true || echo false)" "${RR_CHUNK:-0}" "${RR_INIT:-dump}" "$rrp" "$tok" "$(esc "$b")" "$wall" > "$out/result.json"
  if [ $ok = 1 ]; then s="all_ok"; else s="FIRST BAD block $bad ($field: $err)"; fi
  [ "$block0" != merged ] || s="$s; block 0 = GENESIS's header over the init alloc, not GENESIS's own (Rust's regenesis gives $gh0)"
  echo "rust_replay: $(basename "$chain") blocks 1..$n ($txs txs): Rust $ver accepted $acc of $n: $s ($wall s)" | tee "$out/summary"
  [ $ok = 1 ] && [ $split_rc = 0 ] ;;
*) die "unknown command $cmd" ;;
esac

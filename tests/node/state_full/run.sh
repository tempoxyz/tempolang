#!/bin/sh
# Stateful node checks: src-tl/node/state_full.tl (full state from genesis
# over tl-store's state.tl, sources.sh STATE_FILES=full).
# usage: tests/node/state_full/run.sh <tlc> [blocks.txt]   (from the repository root)
#  1. drivers/node_state_full.tl over each genesis vector (presto, moderato):
#     the alloc's root through prestate_* (incremental = state_root_full),
#     500 seeded overlay steps (state_root_full every 50th), the stacked-block round
#     and one block of 1048576 writes (past tl-store's old journal cap of
#     524288 records, exit 82, which a devnet at 400 tx/s reached) sealed,
#     reopened and committed; 0 mismatches.
#     Canaries 1 (a sealed overlay loses a record) and 2 (a drop leaves
#     the dropped writes applied) must each be caught as a mismatch (an M line; the run may then trap
#     on the corrupted state).
#     drivers/node_state_cc_full.tl: TIP-1108 config commitments in the
#     account leaves (roots against alloy-trie's, incremental and
#     state_root_full), the journal and overlay switches.
#  2. drivers/node_import.tl built with STATE_FILES=full over
#     presto_genesis: no prestate or witness lines are used after block 0,
#     every block's parent root (block 1: the genesis root) must match the
#     state (unavailable state=0). With [blocks.txt] (genesis.sh lines then
#     fetch.sh lines of blocks 1..N, no PRE) it imports that range too and
#     prints its summary and wall time, and the voter's.
# Exits 1 on any failure.
set -eu
TLC=$1
S=src-tl
D=tests/node
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
export STATE_FILES=full
# with the r3 engine linked (store/state_r3.tl; on at run time unless TL_FULL_R3=0)
export FULL_R3=${FULL_R3:-1}
. "$S/node/sources.sh" > /dev/null
T=${STORE_DIR:-$S/store}
if [ -f "$T/keccak.tl" ]; then K="$T/keccak.tl"; else K="$S/crypto/keccak.tl $S/crypto/keccak_f.tl"; fi
# The state driver links no exec seam: sources.sh's generated sf_exec.tl
# becomes a no-op there.
echo 'fn sf_exec_full() -> u64 { return 0; }' > "$OUT/sf_exec.tl"
# node/iface.tl's if_nohist, which node/state_full.tl reads (f60d20c9): this build links no iface.tl
echo 'var if_nohist: u64;' >> "$OUT/sf_exec.tl"
# and its if_root_here, which node/state_full.tl sets (TL_FULL_R3)
echo 'var if_root_here: u64;' >> "$OUT/sf_exec.tl"
# store/state_r3.tl's r3 (in $ST) needs the JIT keccak
K="$K $S/crypto/jit_map.tl $S/crypto/x86_jit.tl $S/crypto/keccak_jit.tl $JITCK"
# (with FULL_R3=1, sources.sh puts store/mpt.tl in $ST; it is linked below)
SF=$(echo " $ST " | sed "s| $S/node/state_full.tl | |; s| $T/mpt.tl | |; s| [^ ]*/sf_exec.tl | $OUT/sf_exec.tl |")
"$TLC" build0 $S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/vectors.tl $K $T/mpt.tl $T/state_root.tl $SF \
  $S/node/state_full.tl $S/node/state_api.tl $S/sys.tl $S/drivers/node_state_full.tl -o "$OUT/sf" > /dev/null
fail=0
"$TLC" build0 $S/rt.tl $S/node/hex.tl $S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $K $T/mpt.tl $T/state_root.tl $SF \
  $S/node/state_full.tl $S/node/state_api.tl $S/drivers/node_state_cc_full.tl -o "$OUT/cc" > /dev/null
"$OUT/cc" < /dev/null || fail=1
for v in presto_genesis moderato_genesis; do
  gzip -dc $D/vectors/$v.txt.gz > "$OUT/$v.txt"
  if "$OUT/sf" 500 1 0 50 < "$OUT/$v.txt" > "$OUT/log"; then :; else fail=1; fi
  sed "s|^|$v: |" "$OUT/log"
  for c in 1 2; do
    "$OUT/sf" 500 1 $c 50 < "$OUT/$v.txt" > "$OUT/clog" || true
    if grep -q "^M " "$OUT/clog"; then echo "$v: canary $c caught"; else echo "$v: canary $c NOT caught"; fail=1; fi
  done
done
HEAD="$S/rt.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $S/node/vectors.tl $S/node/sighash.tl $S/node/authhash.tl \
  $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import" > /dev/null
for v in presto_genesis moderato_genesis; do
  "$OUT/import" < "$OUT/$v.txt" | grep -E '^(blocks|unavailable)' | sed "s|^|$v import: |" > "$OUT/imp"
  cat "$OUT/imp"
  grep -q 'genesis_root=1' "$OUT/imp" && grep -q 'unavailable .*state=0 ' "$OUT/imp" || { echo "$v import: parent roots do not match the full state"; fail=1; }
done
# The voter hooks (node/voter.tl) on the full state: anchored on block 0
# (the genesis A/S lines load the alloc), each block verified and finalized
# from the state alone. Summary printed (block roots past genesis depend on
# the exec seam).
if [ -f scripts/node-witness/build-voter.sh ]; then
  sh scripts/node-witness/build-voter.sh "$TLC" "$OUT/voter" > /dev/null
  "$OUT/voter" < "$OUT/presto_genesis.txt" | grep '^voter ' | sed 's|^|presto_genesis |'
fi
if [ $# -ge 2 ]; then
  t0=$(date +%s%N)
  "$OUT/import" < "$2" | grep -E '^(blocks|unavailable)' | sed 's|^|range import: |'
  t1=$(date +%s%N)
  echo "range import: wall_ms=$(( (t1 - t0) / 1000000 ))"
  if [ -x "$OUT/voter" ]; then
    "$OUT/voter" < "$2" | grep '^voter ' | sed 's|^|range |'
    t2=$(date +%s%N)
    echo "range voter: wall_ms=$(( (t2 - t1) / 1000000 ))"
  fi
fi
if [ $fail = 0 ]; then echo "state_full: ok"; else echo "state_full: FAIL"; exit 1; fi

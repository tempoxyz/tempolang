#!/bin/sh
# TL_XE_DEFER=1 (src-tl/xe/xe_dfr.tl, docs/engine/xe_x3.md "The state root
# off the leader"): xe's pipeline proposes block N once its state root, which
# the store computes while the leader executes N + 1 on N's provisional
# post-state, arrives. The offline builder (scripts/node-build/bench.sh
# XE_PIPE=1 XE=3: a STATE_FILES=xe build proposing through
# src-tl/xe/xe_pipe.tl, CHECK=1: its sequential TL_XE=3 chain imported by the
# full validator, every root checked) builds each input; the same binary
# then builds it again with TL_XE=3 and, once with TL_XE=3 and once with
# TL_XE=4 (the sealer process, xe_x4.tl), TL_XE_DEFER=1
# TL_XE_DEFER_TS=<the block interval> (the block executed ahead takes the
# timestamp the next call passes). Every block the deferred run proposes
# must be the sequential run's byte for byte (the chain lines: the funding
# lines, then B <n> <hash> and R <block RLP>; a block hash covers its state,
# receipts and transactions roots), with the same transactions and gas in
# all: the sequential builder ends with empty blocks the deferred one,
# which stops with the pool empty, does not make. The r3 inputs run a
# builder whose roots go through r3 (FULL_R3=1, TL_FULL_R3=1: the root
# posted to r3's workers, store/state_r3.tl sr3_post, and taken at the next
# call, sr3_take, node/pipe_st_r3.tl: xdf_r3post > 0), the others root at
# once in the post (store/state_r3_none.tl: the renames and provisional
# seals alone).
# Canaries on txg3 under TL_XE=4 (TL_XE_DEFER_CANARY), each must change the
# chain: 1, the third root taken is the one taken before it (a take before
# block N's close); 2, the next block's EIP-2935 slot of its parent
# rewritten after its root was posted (a write that misses its block's
# close).
# Inputs (150 transactions a block, val_full's genesis):
#   txg      TXG=1, every transaction hot, roots at once
#   txg3     the same over r3
#   mix3     MIX "1 1 1 1 30 1" over r3: general transactions, some struck
#            and retried
#   decoy3   txg with NB_DECOY=3 over r3: a pending block on the decoy is
#            dropped (its root read and discarded, its refs back to the
#            queue) and the real proposal builds at once (xdf_drop > 0)
#   cut3     txg with a block gas limit of 2,000,000 over r3: 46 blocks
#   extra    MIX 1 with NB_EXTRA=3: 300 bytes of extra data every third
#            block, carried (xdf_xok)
#   bh1, bh2 BH=1 / BH=2 over r3: contracts reading block hashes
#            (BLOCKHASH and the EIP-2935 history contract), so the block
#            executed ahead reads the pending block's hash and executes
#            again on the real one (xdf_reexec > 0)
#   evt3     a ring that has come round (TL_NB_RING=7000), arrivals block
#            by block (FEED=1500), over r3
#   refuse3  txg3 with TL_PIPE_REFUSE=3: every third post refused, rooted
#            at once
# usage: tests/node/xe_dfr/run.sh <tlc>   (from the repository root)
# env: W (a work dir to keep; default temporary), DFR_ONLY (inputs to run)
set -eu
TLC=$1
TL0C=${TL0C:-$TLC}
export TL0C
if [ -n "${W:-}" ]; then mkdir -p "$W"; else W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; fi
fail=0
f() { echo "xe_dfr: $*"; fail=1; }
kv() { echo "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
for inp in ${DFR_ONLY:-txg txg3 mix3 decoy3 cut3 extra bh1 bh2 evt3 refuse3}; do
  acc=800; per=2; txg=1; mix=1; decoy=0; extra=0; gl=4000000000; ring=0; bms=500; feed=0; bh=0; r3=0; refuse=0
  case $inp in
    txg) ;;
    txg3) r3=1 ;;
    mix3) acc=600; per=3; txg=0; mix="1 1 1 1 30 1"; r3=1 ;;
    decoy3) decoy=3; r3=1 ;;
    cut3) gl=2000000; r3=1 ;;
    extra) acc=600; per=3; txg=0; extra=3 ;;
    bh1) acc=600; per=3; txg=0; bh=1; r3=1 ;;
    bh2) acc=600; per=3; txg=0; bh=2; r3=1 ;;
    evt3) acc=2000; per=4; ring=7000; bms=2000; feed=1500; r3=1 ;;
    refuse3) r3=1; refuse=3 ;;
    *) f "unknown input $inp"; continue ;;
  esac
  export NB_MAXTX=150 NB_DECOY=$decoy NB_EXTRA=$extra TL_NB_RING=$ring
  sfx=; fr3=0; vr3=
  if [ $r3 = 1 ]; then sfx=-r3; fr3=1; vr3=0; export TL_FULL_R3=1; else unset TL_FULL_R3; fi
  out=$(W=$W ACCOUNTS=$acc PER=$per TXG=$txg MIX="$mix" GAS_LIMIT=$gl BMS=$bms FEED=$feed BH=$bh RCW=0 SIGNERS=4 VALID=25 \
    XE_PIPE=1 XE=3 CHECK=1 FULL_R3=$fr3 VR3=$vr3 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$inp: bench failed: $(echo "$out" | tail -3)"; continue; }
  echo "$out" | grep -q '^RESULT check all_ok=1' || f "$inp: the validator did not import the sequential chain: $(echo "$out" | grep '^RESULT check')"
  [ $r3 = 0 ] || grep -q '^state_full: r3 roots' "$W/out" || f "$inp: the builder's roots did not go through r3"
  nb=$(ls -td "$W"/bin-*/ | head -1)nb-xe-xepipe$sfx
  in=$(echo "$out" | sed -n 's/^bench: input //p' | tail -1)
  [ -s "$in" ] || { f "$inp: no input"; continue; }
  TL_XE=3 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.s" 2> /dev/null || f "$inp: sequential run failed"
  for x in 3 4; do
  dx=$inp.d$x
  env TL_PIPE_REFUSE=$refuse TL_XE=$x TL_XE_DEFER=1 TL_XE_DEFER_TS=$bms "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$dx" 2> /dev/null || f "$inp: deferred run (TL_XE=$x) failed"
  grep '^[ASBR] ' "$W/$inp.s" > "$W/$inp.sc" || :; grep '^[ASBR] ' "$W/$dx" > "$W/$dx.c" || :
  rs=$(grep '^RESULT blocks=' "$W/$inp.s" | head -1 || :); rd=$(grep '^RESULT blocks=' "$W/$dx" | head -1 || :)
  ns=$(grep -c '^B ' "$W/$inp.sc" || :); nd=$(grep -c '^B ' "$W/$dx.c" || :)
  if [ "$nd" -gt 2 ] && head -c "$(wc -c < "$W/$dx.c")" "$W/$inp.sc" | cmp -s - "$W/$dx.c"; then
    echo "xe_dfr: $inp TL_XE=$x: $nd blocks byte for byte (sequential TL_XE=3 $ns) txs=$(kv txs "$rd") gas=$(kv gas "$rd") xdf_piped=$(kv xdf_piped "$rd") xdf_fresh=$(kv xdf_fresh "$rd") xdf_pre=$(kv xdf_pre "$rd") xdf_drop=$(kv xdf_drop "$rd") xdf_local=$(kv xdf_local "$rd") xdf_reexec=$(kv xdf_reexec "$rd") xdf_lost=$(kv xdf_lost "$rd") xdf_seq=$(kv xdf_seq "$rd") xdf_r3post=$(kv xdf_r3post "$rd") xdf_hist=$(kv xdf_hist "$rd") x4_blk=$(kv x4_blk "$rd")"
  else
    f "$inp TL_XE=$x: the deferred chain is not the sequential one ($nd of $ns blocks; $(head -c "$(wc -c < "$W/$dx.c")" "$W/$inp.sc" | cmp - "$W/$dx.c" 2>&1 | head -1))"
  fi
  if [ $x = 4 ] && { [ $txg = 1 ] || [ $inp = mix3 ]; }; then
    # (the MIX 1 inputs, extra and bh, have no hot segment for the sealer)
    v=$(kv x4_blk "$rd"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp TL_XE=4: the sealer sealed no block (x4_blk=$v)"
  fi
  [ "$(kv txs "$rs")" = "$(kv txs "$rd")" ] && [ "$(kv gas "$rs")" = "$(kv gas "$rd")" ] || f "$inp TL_XE=$x: txs/gas differ: sequential $(kv txs "$rs")/$(kv gas "$rs"), deferred $(kv txs "$rd")/$(kv gas "$rd")"
  [ "$(kv all_built "$rd")" = 1 ] || f "$inp TL_XE=$x: not every deferred block built: $rd"
  v=$(kv xdf_piped "$rd"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp TL_XE=$x: no block was pipelined (xdf_piped=$v)"
  [ "$(kv xdf_seq "$rd")" = 0 ] || f "$inp TL_XE=$x: xdf_seq=$(kv xdf_seq "$rd") (want 0)"
  nbk=$(kv blocks "$rd"); loc=$(kv xdf_local "$rd"); post=$(kv xdf_r3post "$rd")
  if [ $refuse = 0 ]; then
    [ "$loc" = 0 ] || f "$inp TL_XE=$x: $loc blocks rooted at once (want none: the store takes every post)"
  else
    [ "$loc" -gt 0 ] && [ "$loc" -lt "$nbk" ] || f "$inp TL_XE=$x: xdf_local=$loc with every third post refused ($nbk blocks)"
  fi
  if [ $r3 = 1 ]; then
    [ -n "$post" ] && [ "$post" -gt 0 ] || f "$inp TL_XE=$x: no root was posted to r3 and read later (xdf_r3post=$post)"
  fi
  case $inp in
    decoy3) v=$(kv xdf_drop "$rd"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp TL_XE=$x: xdf_drop=$v (want > 0)" ;;
    bh1|bh2) v=$(kv xdf_reexec "$rd"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp TL_XE=$x: xdf_reexec=$v (want > 0)" ;;
  esac
  [ "$(kv xdf_lost "$rd")" = 0 ] || f "$inp TL_XE=$x: xdf_lost=$(kv xdf_lost "$rd") (want 0)"
  done
  # the canaries (txg3, TL_XE=4): a take that returns the root before
  # (node/pipe_st_r3.tl, 1) and a write of the next block after its root's
  # post (xe_dfr.tl, 2) must each change the chain
  if [ $inp = txg3 ]; then
    # the canaries' builder: the test seam (src-tl/tests/xe_dfr_canary.tl)
    # in the node's no-op's place (scripts/node-build/build.sh XE_DFR_CANARY=1)
    nbk=$W/nb-canary
    env XE_DFR_CANARY=1 STATE_FILES=xe XE_PIPE=1 FULL_R3=1 sh scripts/node-build/build.sh tests/crypto/tlc.sh "$nbk" > /dev/null 2>&1 || f "$inp: the canaries' builder did not build"
    for c in 1 2; do
      env TL_XE_DEFER_CANARY=$c TL_XE=4 TL_XE_DEFER=1 TL_XE_DEFER_TS=$bms "$nbk" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.k$c" 2> /dev/null || :
      grep '^[ASBR] ' "$W/$inp.k$c" > "$W/$inp.k$c.c" || :
      if [ "$(grep -c '^B ' "$W/$inp.k$c.c" || :)" -gt 2 ] && head -c "$(wc -c < "$W/$inp.k$c.c")" "$W/$inp.sc" | cmp -s - "$W/$inp.k$c.c"; then
        f "$inp: canary $c not caught (the chain is the sequential one)"
      else
        echo "xe_dfr: $inp: canary $c caught ($(head -c "$(wc -c < "$W/$inp.k$c.c")" "$W/$inp.sc" | cmp - "$W/$inp.k$c.c" 2>&1 | head -1))"
      fi
    done
  fi
done
unset NB_MAXTX NB_DECOY NB_EXTRA TL_NB_RING TL_FULL_R3
[ $fail = 0 ] && echo "xe_dfr: ok" || { echo "xe_dfr: FAILED"; exit 1; }

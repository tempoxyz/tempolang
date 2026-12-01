#!/bin/sh
# TL_PIPE=1 on xe's leader (src-tl/xe/xe_pp.tl, node/pipe.tl's build
# provider pp_prov 1 with PP_F_NOROOTS; docs/engine/xe_pipe_roots.md step
# 3): block N + 1 executes on N's provisional post-state while r3's workers
# root N and the sealer Z builds N's receipts root, N's provisional digest
# carries no root, and N's real seal joins r3's state root, Z's receipts
# root and bloom and the transactions root. The offline builder
# (scripts/node-build/bench.sh XE_PIPE=1 PIPE_PROPOSE=1 FULL_R3=1: a
# STATE_FILES=xe build with node/pipe.tl, state roots through r3, on with
# TL_FULL_R3=1) builds each of tests/node/xe_x3's inputs with TL_XE=4
# TL_PIPE=1 (TL_PIPE_TS=<block ms>: the block executed ahead takes the
# timestamp the next call passes), whose chain the full validator imports
# with every root checked ("RESULT check all_ok=1"), and must print, byte
# for byte:
#   TL_XE=4 TL_PIPE=1 TL_XE_PP_CHECK=1 (every provisional header checked
#     rootless) = TL_XE=4 without the pipeline, in both orders
#     (TL_XE3_ARRIVAL=1), every block after the first executed in the call
#     before it (pp_piped > 0), Z's answers kept for the real seals
#     (x4_dkeep > 0);
#   TL_XE_RSEAL=1 with the pipeline = TL_XE_RSEAL=1 without it, the real
#     seals around Z's list (xpb_zrs > 0);
#   on mix the same with Z 3 ms late on every request (TL_XE4_LAG=3000).
# The chains are compared with the whole pool in before the first block (the
# builder's FEED 0): an arrival between two calls reaches the block executed
# ahead one call later than the sequential pipeline's selection, so with
# arrivals block by block the chains differ by design (evm's did) while each
# is imported with every root checked (the bench run, with the input's
# FEED). A block executed ahead and dropped (a decoy's parent) leaves xe's
# queue as it found it (xe_pp.tl's queue log: its strikes and cuts are made
# only once a block is built on it).
# Canaries on txg and mix (src-tl/tests/xe_canary.tl TL_XE_PP_CANARY), each
# caught: 1 (a bit of the receipts root joined at the real seal flipped)
# and 3 (the third state root taken is the one before: node/pipe_st_r3.tl)
# change the chain; 2 (the provisional header carries a receipts root) is
# refused by TL_XE_PP_CHECK=1's check of every provisional header (xpb_bad
# > 0; 0 without the canary).
# usage: tests/node/xe_pp/run.sh <tlc>   (from the repository root)
# env: W (a work dir to keep), PP_ONLY (the inputs to run, default all)
set -eu
TLC=$1
TL0C=${TL0C:-$TLC}
export TL0C
if [ -n "${W:-}" ]; then mkdir -p "$W"; else W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; fi
fail=0
f() { echo "xe_pp: $*"; fail=1; }
kv() { echo "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
gzip -dc tests/node/val_full/genesis.json.gz | jq '.config.t14Time = 0 | .config.t15Time = 0' > "$W/genesis-t15.json"
for inp in ${PP_ONLY:-txg mix memo decoy cut t15 t15mix cap noacct evt evf evm rpl gcl gpf r3 r3mix}; do
  acc=800; per=2; txg=1; mix=1; zmix=; decoy=0; gl=4000000000; ring=0; live=0; noacct=0; accts=; bms=500; feed=0; rpl=; cold=0
  gen=tests/node/val_full/genesis.json.gz
  case $inp in
    txg|r3) ;;
    mix|r3mix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1" ;;
    memo) zmix="0 1 0 0" ;;
    decoy) decoy=3 ;;
    cut) gl=2000000 ;;
    t15) zmix="45 55 0 0"; gen=$W/genesis-t15.json ;;
    t15mix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1"; gen=$W/genesis-t15.json ;;
    noacct) noacct=1 ;;
    cap) acc=600; per=3; txg=0; mix="1 1 1 1 30 1"; accts=1024 ;;
    evt) acc=2000; per=4; ring=7000; bms=2000; feed=1500 ;;
    evf) acc=2000; per=4; ring=7000; live=1001; bms=2000; feed=1500 ;;
    evm) acc=2000; per=4; txg=0; mix="1 1 1 1 4 1"; ring=4000; bms=2000; feed=1500 ;;
    rpl) acc=2000; per=4; ring=7000; bms=2000; feed=1500; decoy=3; rpl="40 900" ;;
    gcl) acc=2000; per=4; bms=2000; feed=1500; decoy=3; rpl="40 900" ;;
    gpf) acc=2000; per=4; bms=2000; feed=1500; decoy=3; rpl="40 900"; cold=8 ;;
    *) f "unknown input $inp"; continue ;;
  esac
  export NB_MAXTX=150 NB_DECOY=$decoy TL_NB_RING=$ring TL_NB_RING_LIVE=$live TL_NB_NOACCT=$noacct TL_XE3_COLD=$cold TL_FULL_R3=1
  if [ -n "$accts" ]; then export TL_XE_ACCTS=$accts; else unset TL_XE_ACCTS; fi
  # r3 and r3mix: the hot segment's writes stream to r3 every 7 writes
  # (xe_x3.tl x3_r3_tick), while the block before it is still rooting
  case $inp in r3|r3mix) export TL_XE3_R3E_N=7 ;; *) unset TL_XE3_R3E_N ;; esac
  out=$(TL_XE=4 TL_PIPE=1 TL_PIPE_TS=$bms W=$W REPLAY="$rpl" ACCOUNTS=$acc PER=$per TXG=$txg MIX="$mix" ZMIX="$zmix" GAS_LIMIT=$gl BMS=$bms FEED=$feed RCW=0 SIGNERS=4 VALID=25 \
    GENESIS=$gen XE_PIPE=1 XE=4 PIPE_PROPOSE=1 CHECK=1 FULL_R3=1 VR3=0 CANARIES=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$inp: bench failed: $(echo "$out" | tail -3)"; continue; }
  r=$(echo "$out" | grep '^RESULT blocks=' | head -1)
  grep -q '^state_full: r3 roots' "$W/out" || f "$inp: the builder's roots did not go through r3"
  echo "$out" | grep -q '^RESULT check all_ok=1 .* checker_r3=0$' || f "$inp: the validator (mpt_mem roots) did not import the pipelined TL_XE=4 chain: $(echo "$out" | grep '^RESULT check')"
  [ "$(kv all_built "$r")" = 1 ] && [ "$(kv left "$r")" = 0 ] || f "$inp: not every block built: $r"
  echo "xe_pp: $inp: $(echo "$out" | grep '^RESULT check') pp_piped=$(kv pp_piped "$r") pp_fresh=$(kv pp_fresh "$r") pp_idle=$(kv pp_idle "$r") pp_drop=$(kv pp_drop "$r") pp_reexec=$(kv pp_reexec "$r") xpb_rseal=$(kv xpb_rseal "$r") x4_dkeep=$(kv x4_dkeep "$r") x4_dwus=$(kv x4_dwus "$r")"
  nb=$(ls -td "$W"/bin-*/ | head -1)nb-pp-xe-xepipe-r3
  in=$(echo "$out" | sed -n 's/^bench: input //p' | tail -1)
  [ -s "$in" ] || { f "$inp: no input"; continue; }
  ch() { # ch <name> <env...>: the chain of one run into $W/$inp.<name>, its RESULT line into $W/$inp.<name>.r
    c=$1; shift
    env "$@" "$nb" $bms 0 0 0 1 0 0 1 0 < "$in" > "$W/$inp.$c.o" 2> /dev/null || echo "rc=$?" >> "$W/$inp.$c.o"
    grep '^[ASBR] ' "$W/$inp.$c.o" > "$W/$inp.$c" || :
    grep '^RESULT blocks=' "$W/$inp.$c.o" | head -1 > "$W/$inp.$c.r" || :
  }
  same() { # same <a> <b> <what>: the chains byte for byte
    if [ -s "$W/$inp.$1" ] && cmp -s "$W/$inp.$1" "$W/$inp.$2"; then echo "xe_pp: $inp: $3: chains identical ($(grep -c '^B ' "$W/$inp.$1") blocks)"; else f "$inp: $3: the chains differ: $(cmp "$W/$inp.$1" "$W/$inp.$2" 2>&1 | head -1)"; fi
  }

  ch q TL_XE=4
  ch p TL_XE=4 TL_PIPE=1 TL_PIPE_TS=$bms TL_XE_PP_CHECK=1
  same q p "TL_PIPE=1 against TL_XE=4"
  pr=$(cat "$W/$inp.p.r")
  v=$(kv pp_piped "$pr"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: no block executed in the call before it (pp_piped=$v)"
  v=$(kv x4_dkeep "$pr"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: no answer of the sealer kept for a real seal (x4_dkeep=$v)"
  ch qb TL_XE=4 TL_XE3_ARRIVAL=1
  ch pb TL_XE=4 TL_XE3_ARRIVAL=1 TL_PIPE=1 TL_PIPE_TS=$bms TL_XE_PP_CHECK=1
  same qb pb "arrival order"
  ch qr TL_XE=4 TL_XE_RSEAL=1
  ch pr TL_XE=4 TL_XE_RSEAL=1 TL_PIPE=1 TL_PIPE_TS=$bms TL_XE_PP_CHECK=1
  same qr pr "TL_XE_RSEAL=1"
  v=$(kv xpb_zrs "$(cat "$W/$inp.pr.r")"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: TL_XE_RSEAL=1: no real seal around the sealer's list (xpb_zrs=$v)"
  case $inp in
    decoy|rpl|gcl|gpf) v=$(kv pp_drop "$pr"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: no pending block dropped by a decoy (pp_drop=$v)" ;;
  esac
  if [ "$inp" = mix ]; then
    ch pl TL_XE=4 TL_XE4_LAG=3000 TL_PIPE=1 TL_PIPE_TS=$bms
    same q pl "a late sealer"
    ch prl TL_XE=4 TL_XE_RSEAL=1 TL_XE4_LAG=3000 TL_PIPE=1 TL_PIPE_TS=$bms
    same qr prl "TL_XE_RSEAL=1 with a late sealer"
  fi
  case $inp in
    txg|mix)
      for k in 1 3; do
        ch c$k TL_XE=4 TL_PIPE=1 TL_PIPE_TS=$bms TL_XE_PP_CANARY=$k
        if cmp -s "$W/$inp.p" "$W/$inp.c$k"; then f "$inp: the canary TL_XE_PP_CANARY=$k did not change the chain"; else echo "xe_pp: $inp: canary TL_XE_PP_CANARY=$k caught"; fi
      done
      ch c2 TL_XE=4 TL_PIPE=1 TL_PIPE_TS=$bms TL_XE_PP_CANARY=2 TL_XE_PP_CHECK=1
      v=$(kv xpb_bad "$(cat "$W/$inp.c2.r")")
      if [ -n "$v" ] && [ "$v" -gt 0 ]; then echo "xe_pp: $inp: canary TL_XE_PP_CANARY=2 caught ($v provisional headers with a root refused)"; else f "$inp: the canary TL_XE_PP_CANARY=2 was not caught (xpb_bad=$v)"; fi
      v=$(kv xpb_bad "$pr"); [ "$v" = 0 ] || f "$inp: TL_XE_PP_CHECK=1 refused $v provisional seals without the canary" ;;
  esac
done
unset NB_MAXTX NB_DECOY TL_NB_RING TL_NB_RING_LIVE TL_NB_NOACCT TL_XE3_COLD TL_XE_ACCTS TL_FULL_R3 TL_XE3_R3E_N
[ $fail = 0 ] && echo "xe_pp: ok" || { echo "xe_pp: FAILED"; exit 1; }

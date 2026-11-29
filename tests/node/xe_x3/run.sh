#!/bin/sh
# TL_XE=3 (src-tl/xe/xe_x3.tl, docs/engine/xe_x3.md): the xe pipeline's
# leader runs each block's leading hot segment on the xe kernel over the
# selection's XR records, writes its final values into the node state and
# executes the rest (the general segment) through the pipeline's seam; the
# kernel's arenas stay a cache of the node state across blocks. The offline
# builder (scripts/node-build/bench.sh XE_PIPE=1 XE=3: a STATE_FILES=xe
# build proposing through src-tl/xe/xe_pipe.tl) builds each input with
# TL_XE unset and with TL_XE=3: the chains (the funding lines, then B <n>
# <hash> and R <block RLP> per block: a block hash covers its state,
# receipts and transactions roots, bloom and gas) must be byte for byte the
# same, the full validator must import the TL_XE=3 chain with every root
# checked ("RESULT check all_ok=1"; not on the T15 genesis, where the
# validator refuses the builder's block 1 with TL_XE unset too, as
# tests/node/xe_m1 says), and the kernel must have run (x3_hot > 0).
# Inputs (val_full's genesis unless named; 150 transactions a block):
#   txg    TXG=1, txgen's tip20 preset: every transaction hot (x3_gen=0)
#   mix    MIX "1 1 1 1 30 1": EIP-1559, protocol-nonce, 2D-nonce, fresh,
#          expiring (the fee token left to the call's) and fee-token
#          transfers among the same accounts, so general transactions
#          follow hot ones in blocks (x3_gen > 0), write the accounts later
#          hot segments read (x3_inv > 0) and advance the nonce ring the
#          kernel caches (x3_ring > 0); some fail and are retried, so blocks
#          are executed more than once
#   memo   TXG=1 ZMIX "0 1 0 0": every call transferWithMemo
#   decoy  txg with NB_DECOY=3 (a decoy proposal on the same parent in
#          another view before every third block, never finalized): the
#          cache is dropped and filled again (x3_drop > 0)
#   cut    txg with a block gas limit of 2,000,000: the block ends inside
#          the hot segment (x3_cut > 0), the rest back to the queue
#   t15    TXG=1 ZMIX "45 55 0 0" on val_full's genesis with T14 and T15 at
#          time 0 (the scoreboard devnet's forks)
#   t15mix mix on that genesis
#   noacct txg with its senders and recipients holding only TIP-20 storage
#          (no account record: TL_NB_NOACCT=1, as txgen's bloat-dump holders)
#   evt, evf, evm  tests/node/xe_m1's rings that have come round
#          (drivers/node_build.tl TL_NB_RING: the cache fills a wrapped ring
#          of 3,000,000 slots; evictions, the pointer's wrap, hashes in two
#          slots; evf with a live slot the kernel refuses, evm the mix)
# Canaries, each must change the mix chain: TL_XE3_CANARY=1 (the general
# segment's invalidation skipped) and TL_XE_CANARY=1 (one balance the kernel
# writes one higher).
# usage: tests/node/xe_x3/run.sh <tlc>   (from the repository root; tlc a
#        stdin build0 like seed/tlc, used as TL0C when TL0C is unset)
# env: W (a work dir to keep; default temporary), X3_ONLY (the inputs to run,
#      default all, in the order above)
set -eu
TLC=$1
TL0C=${TL0C:-$TLC}
export TL0C
if [ -n "${W:-}" ]; then mkdir -p "$W"; else W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; fi
fail=0
f() { echo "xe_x3: $*"; fail=1; }
kv() { echo "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
gzip -dc tests/node/val_full/genesis.json.gz | jq '.config.t14Time = 0 | .config.t15Time = 0' > "$W/genesis-t15.json"
for inp in ${X3_ONLY:-txg mix memo decoy cut t15 t15mix noacct evt evf evm}; do
  acc=800; per=2; txg=1; mix=1; zmix=; decoy=0; gl=4000000000; ring=0; live=0; noacct=0; bms=500; feed=0
  gen=tests/node/val_full/genesis.json.gz; check=1
  case $inp in
    txg) ;;
    mix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1" ;;
    memo) zmix="0 1 0 0" ;;
    decoy) decoy=3 ;;
    cut) gl=2000000 ;;
    t15) zmix="45 55 0 0"; gen=$W/genesis-t15.json; check=0 ;;
    t15mix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1"; gen=$W/genesis-t15.json; check=0 ;;
    noacct) noacct=1 ;;
    evt) acc=2000; per=4; ring=7000; bms=2000; feed=1500 ;;
    evf) acc=2000; per=4; ring=7000; live=1001; bms=2000; feed=1500 ;;
    evm) acc=2000; per=4; txg=0; mix="1 1 1 1 4 1"; ring=4000; bms=2000; feed=1500 ;;
    *) f "unknown input $inp"; continue ;;
  esac
  export NB_MAXTX=150 NB_DECOY=$decoy TL_NB_RING=$ring TL_NB_RING_LIVE=$live TL_NB_NOACCT=$noacct
  out=$(W=$W ACCOUNTS=$acc PER=$per TXG=$txg MIX="$mix" ZMIX="$zmix" GAS_LIMIT=$gl BMS=$bms FEED=$feed RCW=0 SIGNERS=4 VALID=25 \
    GENESIS=$gen XE_PIPE=1 XE=3 CHECK=$check TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$inp: bench failed: $(echo "$out" | tail -3)"; continue; }
  r=$(echo "$out" | grep '^RESULT blocks=' | head -1)
  if [ $check = 1 ]; then echo "$out" | grep -q '^RESULT check all_ok=1' || f "$inp: the validator did not import the TL_XE=3 chain: $(echo "$out" | grep '^RESULT check')"; fi
  echo "xe_x3: $inp: $(echo "$out" | grep '^RESULT check') x3_hot=$(kv x3_hot "$r") x3_gen=$(kv x3_gen "$r") x3_fill=$(kv x3_fill "$r") x3_inv=$(kv x3_inv "$r") x3_ring=$(kv x3_ring "$r") x3_drop=$(kv x3_drop "$r") x3_cut=$(kv x3_cut "$r") x3_rev=$(kv x3_rev "$r") ns/tx: fill=$(kv x3_fill_ns "$r") kernel=$(kv x3_k_ns "$r") emit=$(kv x3_emit_ns "$r") general=$(kv x3_gen_ns "$r")"
  [ "$(kv all_built "$r")" = 1 ] && [ "$(kv left "$r")" = 0 ] || f "$inp: not every block built: $r"
  ht=$(kv x3_hot "$r"); [ -n "$ht" ] && [ "$ht" -gt 0 ] || f "$inp: the kernel ran no transaction"
  case $inp in
    txg|memo|t15|noacct) [ "$(kv x3_gen "$r")" = 0 ] || f "$inp: x3_gen=$(kv x3_gen "$r"), every transaction should be hot" ;;
    mix|t15mix) for k in x3_gen x3_inv x3_ring; do v=$(kv $k "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: $k=$v (want > 0)"; done ;;
    decoy) v=$(kv x3_drop "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_drop=$v (want > 0)" ;;
    cut) v=$(kv x3_cut "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_cut=$v (want > 0)" ;;
  esac
  nb=$(ls -td "$W"/bin-*/ | head -1)nb-xe-xepipe
  in=$(echo "$out" | sed -n 's/^bench: input //p' | tail -1)
  [ -s "$in" ] || { f "$inp: no input"; continue; }
  "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.a" || f "$inp: TL_XE unset chain run failed"
  TL_XE=3 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.b" || f "$inp: TL_XE=3 chain run failed"
  [ -s "$W/$inp.a" ] || f "$inp: empty chain"
  if cmp -s "$W/$inp.a" "$W/$inp.b"; then echo "xe_x3: $inp: chains identical ($(grep -c '^B ' "$W/$inp.a") blocks)"; else f "$inp: the TL_XE=3 chain differs: $(cmp "$W/$inp.a" "$W/$inp.b" 2>&1 | head -1)"; fi
  if [ "$inp" = mix ]; then
    for c in TL_XE3_CANARY TL_XE_CANARY; do
      env TL_XE=3 $c=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.c" || :
      if cmp -s "$W/$inp.a" "$W/$inp.c"; then f "$inp: the canary $c did not change the chain"; else echo "xe_x3: $inp: canary $c caught"; fi
    done
  fi
done
unset NB_MAXTX NB_DECOY TL_NB_RING TL_NB_RING_LIVE TL_NB_NOACCT
[ $fail = 0 ] && echo "xe_x3: ok" || { echo "xe_x3: FAILED"; exit 1; }

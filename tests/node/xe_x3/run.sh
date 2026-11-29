#!/bin/sh
# TL_XE=3 (src-tl/xe/xe_x3.tl, docs/engine/xe_x3.md): the xe pipeline's
# leader runs each block's leading hot segment on the xe kernel over the
# selection's XR records, writes its final values into the node state and
# executes the rest (the general segment) through the pipeline's seam; the
# kernel's arenas stay a cache of the node state across blocks. The offline
# builder (scripts/node-build/bench.sh XE_PIPE=1 XE=3: a STATE_FILES=xe
# build proposing through src-tl/xe/xe_pipe.tl) builds each input three
# ways: TL_XE unset; TL_XE=3 with TL_XE3_ARRIVAL=1 (arrival order, the hot
# segment the leading run), whose chain (the funding lines, then B <n>
# <hash> and R <block RLP> per block: a block hash covers its state,
# receipts and transactions roots, bloom and gas) must be byte for byte
# TL_XE unset's; and TL_XE=3 (every hot transaction first, x3_order), whose
# chain the full validator must import with every root checked ("RESULT
# check all_ok=1", on the T15 genesis too: the validator runs the genesis's
# fork lines, as the builder does) and which must equal TL_XE unset's where
# every transaction runs hot; the
# kernel must have run (x3_hot > 0), and on the mixes the reordered blocks
# must run more of them hot than arrival order.
# Inputs (val_full's genesis unless named; 150 transactions a block):
#   txg    TXG=1, txgen's tip20 preset: every transaction hot (x3_gen=0)
#   mix    MIX "1 1 1 1 30 1": EIP-1559, protocol-nonce, 2D-nonce, fresh,
#          expiring (the fee token left to the call's) and fee-token
#          transfers among the same accounts, hot and general interleaved
#          in arrival order, so general transactions write the accounts
#          later hot segments read (x3_inv > 0: cells refreshed) and, in
#          arrival order, advance the nonce ring the kernel caches
#          (x3_ring > 0); some fail and are retried, so blocks are executed
#          more than once
#   memo   TXG=1 ZMIX "0 1 0 0": every call transferWithMemo
#   decoy  txg with NB_DECOY=3 (a decoy proposal on the same parent in
#          another view before every third block, never finalized): the
#          cache is dropped and filled again (x3_drop > 0)
#   cut    txg with a block gas limit of 2,000,000: the block ends inside
#          the hot segment (x3_cut > 0), the rest back to the queue
#   t15    TXG=1 ZMIX "45 55 0 0" on val_full's genesis with T14 and T15 at
#          time 0 (the scoreboard devnet's forks)
#   t15mix mix on that genesis
#   cap    mix with xe's account cap lowered (TL_XE_ACCTS=1024: xe_idx.tl's
#          table and the reverse map sized from it)
#   noacct txg with its senders and recipients holding only TIP-20 storage
#          (no account record: TL_NB_NOACCT=1, as txgen's bloat-dump holders)
#   evt, evf, evm  tests/node/xe_m1's rings that have come round
#          (drivers/node_build.tl TL_NB_RING: the cache fills a wrapped ring
#          of 3,000,000 slots; evictions, the pointer's wrap, hashes in two
#          slots; evf with a live slot the kernel refuses, evm the mix)
# On every input the selection's estimate must not learn the ring fill
# (x3_rfill_us, xpp_xs_max on the RESULT line; checked where the fill is
# over 1 ms a transaction of its block: evt, evf).
# Canaries, each must change the mix chain in both orders: TL_XE3_CANARY=1
# (the general segment's refresh skipped) and TL_XE_CANARY=1 (one balance
# the kernel writes one higher).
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
for inp in ${X3_ONLY:-txg mix memo decoy cut t15 t15mix cap noacct evt evf evm}; do
  acc=800; per=2; txg=1; mix=1; zmix=; decoy=0; gl=4000000000; ring=0; live=0; noacct=0; accts=; bms=500; feed=0
  gen=tests/node/val_full/genesis.json.gz; check=1
  case $inp in
    txg) ;;
    mix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1" ;;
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
    *) f "unknown input $inp"; continue ;;
  esac
  export NB_MAXTX=150 NB_DECOY=$decoy TL_NB_RING=$ring TL_NB_RING_LIVE=$live TL_NB_NOACCT=$noacct
  if [ -n "$accts" ]; then export TL_XE_ACCTS=$accts; else unset TL_XE_ACCTS; fi
  out=$(W=$W ACCOUNTS=$acc PER=$per TXG=$txg MIX="$mix" ZMIX="$zmix" GAS_LIMIT=$gl BMS=$bms FEED=$feed RCW=0 SIGNERS=4 VALID=25 \
    GENESIS=$gen XE_PIPE=1 XE=3 CHECK=$check TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$inp: bench failed: $(echo "$out" | tail -3)"; continue; }
  r=$(echo "$out" | grep '^RESULT blocks=' | head -1)
  if [ $check = 1 ]; then echo "$out" | grep -q '^RESULT check all_ok=1' || f "$inp: the validator did not import the TL_XE=3 chain: $(echo "$out" | grep '^RESULT check')"; fi
  echo "xe_x3: $inp: $(echo "$out" | grep '^RESULT check') x3_hot=$(kv x3_hot "$r") x3_gen=$(kv x3_gen "$r") x3_fill=$(kv x3_fill "$r") x3_inv=$(kv x3_inv "$r") x3_ring=$(kv x3_ring "$r") x3_drop=$(kv x3_drop "$r") x3_cut=$(kv x3_cut "$r") x3_rev=$(kv x3_rev "$r") ns/tx: fill=$(kv x3_fill_ns "$r") kernel=$(kv x3_k_ns "$r") emit=$(kv x3_emit_ns "$r") general=$(kv x3_gen_ns "$r") x3_why=$(kv x3_why "$r")"
  [ "$(kv all_built "$r")" = 1 ] && [ "$(kv left "$r")" = 0 ] || f "$inp: not every block built: $r"
  ht=$(kv x3_hot "$r"); [ -n "$ht" ] && [ "$ht" -gt 0 ] || f "$inp: the kernel ran no transaction"
  # the selection does not learn a ring fill (xe_pipe.tl xg_propose less
  # xe_x3.tl x3_once_us): where the fills' us over a block of NB_MAXTX
  # exceed 1 ms a transaction (evt and evf fill a wrapped ring), every
  # sample learned (xpp_xs_max, ns a transaction) is below that, which the
  # fill's own block would not be if it were learned
  rf=$(kv x3_rfill_us "$r"); xm=$(kv xpp_xs_max "$r")
  if [ -z "$rf" ] || [ -z "$xm" ]; then f "$inp: no x3_rfill_us or xpp_xs_max: $r"; else
    rft=$((rf * 1000 / NB_MAXTX))
    echo "xe_x3: $inp: x3_rfill_us=$rf x3_once_us=$(kv x3_once_us "$r") xpp_xns=$(kv xpp_xns "$r") xpp_xs_max=$xm (ring fill $rft ns a transaction of its block)"
    if [ "$rft" -gt 1000000 ]; then [ "$xm" -lt "$rft" ] || f "$inp: the selection learned the ring fill: xpp_xs_max=$xm ns, the fill $rft ns a transaction"; fi
    case $inp in evt|evf) [ "$rft" -gt 1000000 ] || f "$inp: the wrapped ring's fill took $rf us, too little to check the estimate" ;; esac
  fi
  case $inp in
    txg|memo|t15|noacct) [ "$(kv x3_gen "$r")" = 0 ] || f "$inp: x3_gen=$(kv x3_gen "$r"), every transaction should be hot" ;;
    mix|t15mix|cap) v=$(kv x3_inv "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_inv=$v (want > 0)" ;;
    decoy) v=$(kv x3_drop "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_drop=$v (want > 0)" ;;
    cut) v=$(kv x3_cut "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_cut=$v (want > 0)" ;;
  esac
  nb=$(ls -td "$W"/bin-*/ | head -1)nb-xe-xepipe
  in=$(echo "$out" | sed -n 's/^bench: input //p' | tail -1)
  [ -s "$in" ] || { f "$inp: no input"; continue; }
  "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.a" || f "$inp: TL_XE unset chain run failed"
  TL_XE=3 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.b" || f "$inp: TL_XE=3 arrival-order chain run failed"
  TL_XE=3 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.p" || f "$inp: TL_XE=3 chain run failed"
  [ -s "$W/$inp.a" ] || f "$inp: empty chain"
  if cmp -s "$W/$inp.a" "$W/$inp.b"; then echo "xe_x3: $inp: arrival order: chains identical ($(grep -c '^B ' "$W/$inp.a") blocks)"; else f "$inp: the TL_XE=3 TL_XE3_ARRIVAL=1 chain differs: $(cmp "$W/$inp.a" "$W/$inp.b" 2>&1 | head -1)"; fi
  if [ "$(kv x3_gen "$r")" = 0 ]; then
    cmp -s "$W/$inp.a" "$W/$inp.p" && echo "xe_x3: $inp: every transaction hot: chains identical" || f "$inp: every transaction hot, yet the TL_XE=3 chain differs"
  fi
  if [ "$inp" = mix ] || [ "$inp" = t15mix ]; then
    ra=$(TL_XE=3 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 0 0 0 1 0 < "$in" 2> /dev/null | grep '^RESULT blocks=')
    echo "xe_x3: $inp: arrival order: x3_hot=$(kv x3_hot "$ra") x3_gen=$(kv x3_gen "$ra") x3_fill=$(kv x3_fill "$ra") x3_inv=$(kv x3_inv "$ra") x3_ring=$(kv x3_ring "$ra") x3_why=$(kv x3_why "$ra")"
    [ "$(kv x3_hot "$r")" -gt "$(kv x3_hot "$ra")" ] || f "$inp: hot first ran $(kv x3_hot "$r") hot, arrival order $(kv x3_hot "$ra")"
    v=$(kv x3_ring "$ra"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: arrival order x3_ring=$v (want > 0)"
  fi
  if [ "$inp" = mix ]; then
    for c in TL_XE3_CANARY TL_XE_CANARY; do
      env TL_XE=3 TL_XE3_ARRIVAL=1 $c=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.c" || :
      if cmp -s "$W/$inp.a" "$W/$inp.c"; then f "$inp: the canary $c did not change the arrival-order chain"; else echo "xe_x3: $inp: arrival order: canary $c caught"; fi
      env TL_XE=3 $c=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.c" || :
      if cmp -s "$W/$inp.p" "$W/$inp.c"; then f "$inp: the canary $c did not change the chain"; else echo "xe_x3: $inp: canary $c caught"; fi
    done
  fi
done
unset NB_MAXTX NB_DECOY TL_NB_RING TL_NB_RING_LIVE TL_NB_NOACCT TL_XE_ACCTS
[ $fail = 0 ] && echo "xe_x3: ok" || { echo "xe_x3: FAILED"; exit 1; }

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
#   empty  txg with NB_EMPTY=3 (every third block proposed empty: no hot
#          segment): the cache follows the empty blocks (x3_keep > 0, xe_x3.tl
#          x3_keep0) and is never dropped (x3_drop 0), so under TL_XE=4 the
#          ring stays exact across them (x4_cov > 0, no fill read)
#   empmix mix with NB_EMPTY=3: the same, the general transactions' writes
#          before and after the empty blocks refreshed (x3_inv > 0)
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
#          (drivers/node_build.tl TL_NB_RING: a wrapped ring of 3,000,000
#          slots, the cache filling the slots each block reaches;
#          evictions, the pointer's wrap, hashes in two slots; evf with a
#          live slot the kernel refuses, evm the mix)
#   rpl    evt with NB_DECOY=3 and replays (bench.sh REPLAY "40 900":
#          every 40th transaction again 900 lines, some 6 blocks, later
#          with its v byte rewritten: the same replay hash): each replay is
#          invalid on both paths; after a drop its hash is in the node's
#          seen table and not the cache's, so x3_ring_need must read it
#          and refuse it (x3_why 56 > 0)
#   gcl    rpl's replays and decoys on val_full's genesis, whose NonceManager
#          holds no storage: the cache gets the clean-genesis token
#          (x3_gclean=1, xe_x3.tl x3_gclean), its first epoch reads no ring
#          slot or seen entry (x3_cov > 0: the ring was empty when it
#          began) and later ones hold the slots the ring never reached as
#          empty without reading them (x3_esk > 0); each replay after a
#          drop is still refused (x3_why 56 > 0: its seen entry read)
#   gpf    gcl with its first 8 proposals run with x3 off (TL_XE3_COLD=8,
#          xe_x3.tl; x3_why 1 > 0), as before T12: their blocks write the
#          ring before the cache's first epoch, so that epoch starts on
#          NonceManager storage; the token comes from the sealed
#          genesis (node/state_full.tl sf_gnm: x3_gclean=1), the slots past
#          the pointer are held as empty without a read (x3_esk > 0), and
#          the replays of the prefix's transactions are still refused
#          (x3_why 56 > 0; TL_XE3_CANARY=2 must change the chain)
#   gsn    txg on val_full's genesis plus one NonceManager seen entry, live
#          (2^40), for the replay hash of the last hot transaction of block
#          4 of txg's chain (drivers/node_build_xe.tl TL_NB_SEENK=4), a hash
#          no ring slot holds: no token (x3_gclean=0), and no expired-genesis
#          token (x3_gexp=0: a genesis seen value above every block time),
#          so that transaction, a replay from genesis, is refused (x3_why
#          56 > 0)
#   low    txg with every third account holding 13,000 units of each token
#          (TL_NB_LOWBAL=3: one fee and a little more), so transactions
#          pass or fail on the credits earlier transactions of the block
#          give their senders; built with TL_XE_SHARD=4, so the validator
#          imports the sharded chain itself
#   shtxg  txg built with TL_XE_SHARD=6, the validator importing that chain
#   r3, r3mix  txg and mix on a builder whose state roots go through r3
#          (FULL_R3=1, store/state_r3.tl, on with TL_FULL_R3=1; TL_XE3_R3E_N=7: the hot
#          segment's writes stream to r3 every 7 writes, xe_x3.tl
#          x3_r3_tick), every root checked by the validator's mpt_mem roots
#          (VR3=0), and its chains compared as above
# The expired-genesis token (GenesisExpired, xe_x3.tl x3_gexp): on the
# rings TL_NB_RING puts in the genesis (evt, evm, rpl: every seen value 1,
# the pointer 3,000,000 - n / 2, so the arc of slots written since genesis
# wraps at 3,000,000), x3_gexp=1, its epochs hold every slot written since
# genesis (x3_gxc > 0, x3_gxp slots) and their candidates' seen entries
# are not read (x3_gxn > 0); rpl's replays after a drop are still refused
# (their slots held, their cells put) and TL_XE3_CANARY=2 (which also
# skips that hold) changes its chain; on gsn's genesis (a seen value of
# 2^40) none, and TL_XE3_CANARY=4 (the token and its block-time bound
# taken without the check) changes its chain.
# On every input the ring and seen fills read at most what the blocks'
# candidates can reach (x3_rfill_n <= 3 a transaction the kernel ran or
# refused, or that was not hot: x3_hot plus x3_why's counts, plus 2 a ring
# slot the general segment wrote or an epoch held as written since
# genesis, x3_gxp): no fill of the whole ring.
# TL_XE=4 (src-tl/xe/xe_x4.tl, docs/engine/xe_shard_exec.md: the hot
# segment's receipts, bloom and receipts root built by a forked sealer, not
# the leader) on every input: its chain byte for byte TL_XE=3's, in both
# orders (so the validator's import of TL_XE=3's chain covers it), the
# sealer's transactions root equal to the seal's (TL_XE4_TXR=1: the run
# halts otherwise), the sealer used (x4_blk > 0), and on txg and mix the
# canary TL_XE4_CANARY=1 (the sealer's first hot receipt one gas higher)
# changes the chain; where no cache drop happens on a genesis with the
# clean-genesis token (no NonceManager storage) the ring is loaded once and
# exact (x4_cov > 0, x3_rfill_n 0; on gsn's it must not be: its genesis
# entry's replay would run hot), and on evf TL_XE4_CANARY=2 (coverage
# claimed without the load) changes the chain; on mix, the same with the sealer 3 ms late on every
# request (TL_XE4_LAG=3000: a block's FIN post reaches it before its HOT
# is read), in both orders.
# TL_X3_COV=1 (src-tl/xe/xe_x3r.tl: the ring loaded whole once an epoch, so
# coverage holds under TL_XE=3) with TL_X3_STRICT=1 on every input: its
# chain TL_XE=3's in both orders, x3r_bad=0, and where no cache drop happens
# and the clean-genesis token was minted (x3_gclean=1) covered with no fill
# read but the ring syncs of hot transactions that reverted (x3r_cov=1,
# x3_rfill_n at most 2 x3_rev: 0 but on low).
# TL_XE_SHARD=P (src-tl/xe/xe_shard.tl: the hot segment's candidates on P
# shards by sender, xe_par.tl's rounds; a position the shards cannot prove
# deferred to the leader's serial kernel) on every input, P 2, 4 and 6 (and
# 3 and 8 on txg, mix, low, evf and rpl): its chain byte for byte
# TL_XE=3's; TL_XE=4 with P=4 the same, TL_XE3_ARRIVAL=1 with P=4 the
# arrival-order chain; the shards ran transactions (xsh_tx > 0) wherever
# the kernel did; with the always-defer canary (TL_XE_SHARD_CANARY=1 in
# this CANARIES=1 build: every position deferred) the chain is still
# TL_XE=3's and the shards ran nothing; on txg no position is deferred
# (xsh_def=0: no conflict); on low positions are deferred, some of them
# succeed on the serial kernel (funded by a credit earlier in the block,
# which the shards' bound does not count) and some fail there (funded only
# by a credit later in the block, as TL_XE=3 fails them). Each arm prints
# the shards' RESULT fields (xsh_*).
# Canaries, each must change the mix chain in both orders: TL_XE3_CANARY=1
# (the general segment's refresh skipped) and TL_XE_CANARY=1 (one balance
# the kernel writes one higher); rpl's, gcl's and gpf's in both orders:
# TL_XE3_CANARY=2 (the candidates' seen entries not read: a replay runs
# hot); and gsn's in both orders: TL_XE3_CANARY=3 (the clean-genesis token
# minted without its check: the genesis entry's replay runs hot) and
# TL_XE3_CANARY=4 (the expired-genesis token minted and taken without its
# checks: the same).
# Named adversarial inputs for TL_XE_SHARD's deferral (tests/node/xe_x3/
# adv.sh: one block among eight accounts; s, account 0, holds 13,000 units,
# one fee's precharge and 1,000 more; tx_i sends 12,500 from s and succeeds
# only after tx_j's 20,000 to s, from account 1, which no P puts on s's
# shard): every arm prints each transaction's receipt (TL_NB_RCPT=1) and
# tests/node/xe_x3/rcpt.py names tx_i's and tx_j's (block, position,
# status, gas used, cumulative gas):
#   jgti   tx_j after tx_i: on the generic path (TL_XE unset, the reference)
#          tx_i fails (status 0, before tx_j); TL_XE=3 in arrival order and
#          TL_XE_SHARD=2 and 4 in arrival order give that chain and that
#          receipt; TL_XE=3 (hot first) runs tx_i on the kernel, which
#          reverts it, so it leaves the hot segment for the general one
#          (after tx_j), and TL_XE_SHARD=2 and 4 give that chain and those
#          receipts too; the shards deferred it (xsh_why 4: the transfer
#          above the bound) and the serial kernel failed it (xsh_def_ok 0):
#          a shard never counts a credit of a later position
#   jlti   tx_j before tx_i: tx_i succeeds on every path, hot (before the
#          general segment), and with P = 2 and 4 the shards defer it and
#          the serial kernel runs it to success (xsh_def_ok 1): the credit
#          of an earlier position, from another shard, counts
# each with TL_XE=4 at P=4 as well, and the chain the builder made with
# TL_XE_SHARD=4 imported by the full validator with every root checked.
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
# gsn's genesis: val_full's plus a live seen entry for the replay hash of
# block 4's last hot transaction in txg's chain (the same transactions:
# bench.sh signs them from the accounts and the C line alone)
gsn_gen() {
  TL_XE3_COLD=0                      # (gpf's, exported)
  o=$(W=$W ACCOUNTS=800 PER=2 TXG=1 MIX=1 BMS=500 FEED=0 RCW=0 SIGNERS=4 VALID=25 GENESIS=tests/node/val_full/genesis.json.gz XE_PIPE=1 XE=3 CHECK=0 CANARIES=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || return 1
  gi=$(echo "$o" | sed -n 's/^bench: input //p' | tail -1)
  gb=$(ls -td "$W"/bin-*/ | head -1)nb-xe-xepipe
  sk=$(TL_XE=3 TL_NB_SEENK=4 "$gb" 500 0 0 0 1 0 0 1 0 < "$gi" 2> /dev/null | sed -n 's/^nbx seenk //p' | head -1)
  [ -n "$sk" ] || return 1
  gzip -dc tests/node/val_full/genesis.json.gz | jq --arg k "$sk" '.alloc["0x4e4f4e4345000000000000000000000000000000"].storage = {($k): "0x10000000000"}' > "$W/genesis-seen.json"
}
# a named input (jgti, jlti): its arms and their receipts
adv_rc() { # adv_rc <inp> <tag> <env...>: the chain to W/<inp>.<tag>, the named receipts to W/<inp>.<tag>.r
  ai=$1; at=$2; shift 2
  env NB_MAXTX=150 TL_NB_LOWBAL=1000 TL_NB_RCPT=1 "$@" "$anb" 500 0 0 0 1 0 0 1 0 < "$W/$ai.in" > "$W/$ai.$at.o" 2> /dev/null || f "$ai: $at: the chain run failed"
  grep '^[ASBR] ' "$W/$ai.$at.o" > "$W/$ai.$at" || :
  python3 tests/node/xe_x3/rcpt.py "$W/$ai.in.names" "$W/$ai.$at.o" > "$W/$ai.$at.r" || f "$ai: $at: rcpt.py failed"
  ash=$(grep '^RESULT blocks=' "$W/$ai.$at.o" | head -1)
}
adv_kv() { sed -n "s/^$1 .* $2=\([^ ]*\).*/\1/p" "$3" | head -1; }
adv_run() {
  ai=$1
  # the binaries (a small txg build signs little) and the genesis lines
  o=$(W=$W ACCOUNTS=16 PER=1 TXG=1 MIX=1 BMS=500 FEED=0 RCW=0 SIGNERS=2 VALID=25 GENESIS=tests/node/val_full/genesis.json.gz XE_PIPE=1 XE=3 CHECK=0 CANARIES=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$ai: bench failed: $(echo "$o" | tail -3)"; return 0; }
  ab=$(ls -td "$W"/bin-*/ | head -1)
  anb=${ab}nb-xe-xepipe
  sh src-tl/node/genesis.sh "$W/genesis.json" - | awk '$1 == "E" { $4 = 4000000000 } $1 == "G" { $4 = 4000000000 } { print }' > "$W/$ai.gen" || { f "$ai: genesis.sh failed"; return 0; }
  sh tests/node/xe_x3/adv.sh "$ai" "$ab" "$W/$ai.gen" "$W/$ai.in" || { f "$ai: adv.sh failed"; return 0; }
  adv_rc "$ai" a TL_XE=0
  adv_rc "$ai" b TL_XE=3 TL_XE3_ARRIVAL=1
  adv_rc "$ai" p TL_XE=3
  echo "xe_x3: $ai: reference (TL_XE unset): $(tr '\n' ' ' < "$W/$ai.a.r")"
  echo "xe_x3: $ai: TL_XE=3 (hot first): $(tr '\n' ' ' < "$W/$ai.p.r")"
  cmp -s "$W/$ai.a" "$W/$ai.b" && cmp -s "$W/$ai.a.r" "$W/$ai.b.r" || f "$ai: TL_XE=3 in arrival order: the chain or the named receipts differ from the reference's"
  ia=$(adv_kv tx_i pos "$W/$ai.a.r"); ja=$(adv_kv tx_j pos "$W/$ai.a.r"); sa=$(adv_kv tx_i status "$W/$ai.a.r")
  ip=$(adv_kv tx_i pos "$W/$ai.p.r"); jp=$(adv_kv tx_j pos "$W/$ai.p.r"); sp=$(adv_kv tx_i status "$W/$ai.p.r")
  [ -n "$ia" ] && [ -n "$ja" ] && [ -n "$ip" ] && [ -n "$jp" ] || { f "$ai: a named transaction is not in the chain"; return 0; }
  case $ai in
    jgti) [ "$sa" = 0 ] && [ "$ia" -lt "$ja" ] || f "$ai: the reference's tx_i should fail before tx_j (status=$sa pos=$ia, tx_j $ja)"
          [ "$ip" -gt "$jp" ] || f "$ai: TL_XE=3: tx_i should have left the hot segment for the general one (pos=$ip, tx_j $jp)" ;;
    jlti) [ "$sa" = 1 ] && [ "$sp" = 1 ] && [ "$ia" -gt "$ja" ] && [ "$ip" -gt "$jp" ] || f "$ai: tx_i should succeed after tx_j (reference status=$sa pos=$ia, TL_XE=3 status=$sp pos=$ip)" ;;
  esac
  for P in 2 4; do
    for ord in p b; do
      if [ $ord = p ]; then adv_rc "$ai" s$P$ord TL_XE=3 TL_XE_SHARD=$P; else adv_rc "$ai" s$P$ord TL_XE=3 TL_XE3_ARRIVAL=1 TL_XE_SHARD=$P; fi
      shk="xsh_p=$(kv xsh_p "$ash") xsh_tx=$(kv xsh_tx "$ash") xsh_def=$(kv xsh_def "$ash") xsh_def_ok=$(kv xsh_def_ok "$ash") xsh_rnd=$(kv xsh_rnd "$ash") xsh_pfx=$(kv xsh_pfx "$ash") xsh_why=$(kv xsh_why "$ash")"
      on="hot first"; [ $ord = b ] && on="arrival order"
      if cmp -s "$W/$ai.$ord" "$W/$ai.s$P$ord" && cmp -s "$W/$ai.$ord.r" "$W/$ai.s$P$ord.r"; then
        echo "xe_x3: $ai: TL_XE_SHARD=$P ($on): chain and named receipts identical: $(tr '\n' ' ' < "$W/$ai.s$P$ord.r")($shk)"
      else
        f "$ai: TL_XE_SHARD=$P ($on): the chain or the named receipts differ: $(tr '\n' ' ' < "$W/$ai.s$P$ord.r")($shk)"
      fi
      [ "$(kv xsh_p "$ash")" = "$P" ] || f "$ai: TL_XE_SHARD=$P: the shards did not run ($shk)"
      d=$(kv xsh_def "$ash"); dk=$(kv xsh_def_ok "$ash")
      kv xsh_why "$ash" | tr ',' '\n' | grep -q '^4:' || f "$ai: TL_XE_SHARD=$P: tx_i was not deferred for its transfer above the bound ($shk)"
      case $ai in
        jgti) [ "$d" = 1 ] && [ "$dk" = 0 ] || f "$ai: TL_XE_SHARD=$P: want tx_i alone deferred, failing on the serial kernel ($shk)" ;;
        jlti) [ "$d" = 1 ] && [ "$dk" = 1 ] || f "$ai: TL_XE_SHARD=$P: want tx_i alone deferred, succeeding on the serial kernel ($shk)" ;;
      esac
    done
  done
  # the credit canaries (TL_XESH_CANARY=1: the last shard's credits dropped;
  # 2: a shard's first credit applied twice): on jlti tx_j's credit to s
  # comes from s's other shard
  if [ "$ai" = jlti ]; then
    for cv in 1 2; do
      adv_rc "$ai" sc$cv TL_XE=3 TL_XE_SHARD=2 TL_XESH_CANARY=$cv
      if cmp -s "$W/$ai.p" "$W/$ai.sc$cv"; then f "$ai: the credit canary TL_XESH_CANARY=$cv did not change the chain"; else echo "xe_x3: $ai: TL_XE_SHARD=2: credit canary TL_XESH_CANARY=$cv caught"; fi
    done
  fi
  adv_rc "$ai" q4 TL_XE=4 TL_XE4_TXR=1 TL_XE_SHARD=4
  cmp -s "$W/$ai.p" "$W/$ai.q4" && cmp -s "$W/$ai.p.r" "$W/$ai.q4.r" && echo "xe_x3: $ai: TL_XE=4 TL_XE_SHARD=4: chain and named receipts identical" || f "$ai: TL_XE=4 TL_XE_SHARD=4: the chain or the named receipts differ"
  # the reference imports the chain the shards built (every root checked)
  o=$(env TL_XE_SHARD=4 NB_MAXTX=150 TL_NB_LOWBAL=1000 INPUT=$W/$ai.in W=$W BMS=500 FEED=0 RCW=0 SIGNERS=2 GENESIS=tests/node/val_full/genesis.json.gz XE_PIPE=1 XE=3 CHECK=1 CANARIES=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$ai: the TL_XE_SHARD=4 build with CHECK failed: $(echo "$o" | tail -3)"; return 0; }
  echo "$o" | grep -q '^RESULT check all_ok=1 .* checker_r3=0$' && echo "xe_x3: $ai: TL_XE_SHARD=4's chain: $(echo "$o" | grep '^RESULT check')" || f "$ai: the validator did not import TL_XE_SHARD=4's chain: $(echo "$o" | grep '^RESULT check')"
}
for inp in ${X3_ONLY:-jgti jlti txg mix memo decoy empty empmix cut t15 t15mix cap noacct evt evf evm rpl gcl gpf gsn low shtxg r3 r3mix}; do
  case $inp in jgti|jlti) adv_run "$inp"; continue ;; esac
  acc=800; per=2; txg=1; mix=1; zmix=; decoy=0; empty=0; gl=4000000000; ring=0; live=0; noacct=0; accts=; bms=500; feed=0; rpl=; r3=0; cold=0; low=0; shb=
  gen=tests/node/val_full/genesis.json.gz; check=1
  case $inp in
    txg) ;;
    mix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1" ;;
    memo) zmix="0 1 0 0" ;;
    decoy) decoy=3 ;;
    empty) empty=3 ;;
    empmix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1"; empty=3 ;;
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
    gsn) gen=$W/genesis-seen.json; [ -s "$gen" ] || gsn_gen || { f "gsn: no seen key for its genesis"; continue; } ;;
    low) low=3; shb=4 ;;
    shtxg) shb=6 ;;
    r3) r3=1 ;;
    r3mix) acc=600; per=3; txg=0; mix="1 1 1 1 30 1"; r3=1 ;;
    *) f "unknown input $inp"; continue ;;
  esac
  export NB_MAXTX=150 NB_DECOY=$decoy NB_EMPTY=$empty TL_NB_RING=$ring TL_NB_RING_LIVE=$live TL_NB_NOACCT=$noacct TL_XE3_COLD=$cold TL_NB_LOWBAL=$low
  # the builder's own TL_XE_SHARD (low, shtxg): the validator imports the sharded chain
  if [ -n "$shb" ]; then export TL_XE_SHARD=$shb; else unset TL_XE_SHARD; fi
  if [ -n "$accts" ]; then export TL_XE_ACCTS=$accts; else unset TL_XE_ACCTS; fi
  # r3: the builder linked with r3's roots (its own binary: bench.sh's
  # -r3), the validator on its mpt_mem roots
  sfx=; fr3=0; vr3=
  if [ $r3 = 1 ]; then sfx=-r3; fr3=1; vr3=0; export TL_FULL_R3=1 TL_XE3_R3E_N=7; else unset TL_FULL_R3 TL_XE3_R3E_N; fi
  out=$(W=$W REPLAY="$rpl" ACCOUNTS=$acc PER=$per TXG=$txg MIX="$mix" ZMIX="$zmix" GAS_LIMIT=$gl BMS=$bms FEED=$feed RCW=0 SIGNERS=4 VALID=25 \
    GENESIS=$gen XE_PIPE=1 XE=3 CHECK=$check FULL_R3=$fr3 VR3=$vr3 CANARIES=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$inp: bench failed: $(echo "$out" | tail -3)"; continue; }
  r=$(echo "$out" | grep '^RESULT blocks=' | head -1)
  [ $r3 = 0 ] || grep -q '^state_full: r3 roots' "$W/out" || f "$inp: the builder's roots did not go through r3"
  if [ $check = 1 ]; then echo "$out" | grep -q '^RESULT check all_ok=1 .* checker_r3=0$' || f "$inp: the validator (mpt_mem roots, checker_r3=0) did not import the TL_XE=3 chain: $(echo "$out" | grep '^RESULT check')"; fi
  echo "xe_x3: $inp: $(echo "$out" | grep '^RESULT check') x3_hot=$(kv x3_hot "$r") x3_gen=$(kv x3_gen "$r") x3_fill=$(kv x3_fill "$r") x3_inv=$(kv x3_inv "$r") x3_ring=$(kv x3_ring "$r") x3_drop=$(kv x3_drop "$r") x3_cut=$(kv x3_cut "$r") x3_rev=$(kv x3_rev "$r") ns/tx: fill=$(kv x3_fill_ns "$r") kernel=$(kv x3_k_ns "$r") emit=$(kv x3_emit_ns "$r") rest_us/block=$(kv x3_rest_us "$r") x3_why=$(kv x3_why "$r")"
  [ "$(kv all_built "$r")" = 1 ] && [ "$(kv left "$r")" = 0 ] || f "$inp: not every block built: $r"
  ht=$(kv x3_hot "$r"); [ -n "$ht" ] && [ "$ht" -gt 0 ] || f "$inp: the kernel ran no transaction"
  # the ring and seen fills read only what the blocks reach (x3_ring_need:
  # per candidate its ring slot, that slot's hash's seen entry and its own;
  # x3_ring_sync: per general ring slot the slot and its hash's entry)
  rf=$(kv x3_rfill_us "$r"); rn=$(kv x3_rfill_n "$r")
  if [ -z "$rf" ] || [ -z "$rn" ]; then f "$inp: no x3_rfill_us or x3_rfill_n: $r"; else
    nw=$(kv x3_why "$r" | tr ',' '\n' | awk -F: '{ n += $2 } END { print n + 0 }')
    lim=$(( 3 * ($(kv x3_hot "$r") + nw) + 2 * $(kv x3_ring "$r") + 2 * $(kv x3_gxp "$r") ))
    echo "xe_x3: $inp: x3_rfill_us=$rf x3_rfill_n=$rn (at most $lim) x3_once_us=$(kv x3_once_us "$r") xpp_xns=$(kv xpp_xns "$r") xpp_xs_max=$(kv xpp_xs_max "$r")"
    [ "$rn" -le "$lim" ] || f "$inp: the ring and seen fills read $rn values, more than the blocks reach ($lim)"
  fi
  case $inp in
    txg|memo|t15|noacct|r3) [ "$(kv x3_gen "$r")" = 0 ] || f "$inp: x3_gen=$(kv x3_gen "$r"), every transaction should be hot" ;;
    mix|t15mix|cap|r3mix) v=$(kv x3_inv "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_inv=$v (want > 0)" ;;
    empty|empmix) v=$(kv x3_keep "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_keep=$v (want > 0: the cache follows the empty blocks)"
         [ "$(kv x3_drop "$r")" = 0 ] || f "$inp: x3_drop=$(kv x3_drop "$r") (want 0: an empty block does not drop the cache)"
         if [ $inp = empmix ]; then v=$(kv x3_inv "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_inv=$v (want > 0)"; fi
         echo "xe_x3: $inp: x3_keep=$(kv x3_keep "$r") x3_drop=$(kv x3_drop "$r")" ;;
    decoy) v=$(kv x3_drop "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_drop=$v (want > 0)" ;;
    cut) v=$(kv x3_cut "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_cut=$v (want > 0)" ;;
    rpl) v=$(kv x3_why "$r" | tr ',' '\n' | sed -n 's/^56://p'); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: no replay refused (x3_why=$(kv x3_why "$r"))"
         v=$(kv x3_drop "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_drop=$v (want > 0)" ;;
    gcl) v=$(kv x3_why "$r" | tr ',' '\n' | sed -n 's/^56://p'); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: no replay refused (x3_why=$(kv x3_why "$r"))"
         v=$(kv x3_drop "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_drop=$v (want > 0)"
         v=$(kv x3_esk "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_esk=$v (want > 0: empty slots held without a read)" ;;
    gpf) v=$(kv x3_why "$r" | tr ',' '\n' | sed -n 's/^56://p'); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: no replay refused (x3_why=$(kv x3_why "$r"))"
         v=$(kv x3_why "$r" | tr ',' '\n' | sed -n 's/^1://p'); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: no block before T12 ran with x3 off (x3_why=$(kv x3_why "$r"))"
         v=$(kv x3_esk "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_esk=$v (want > 0: empty slots held without a read)" ;;
    gsn) v=$(kv x3_why "$r" | tr ',' '\n' | sed -n 's/^56://p'); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: the genesis entry's replay was not refused (x3_why=$(kv x3_why "$r"))" ;;
  esac
  # the clean-genesis token: on every input on a genesis with no
  # NonceManager storage (the first epoch then reads nothing: x3_cov > 0,
  # but on gpf's, whose first epoch starts past the ring's prefix), never
  # on one with any (TL_NB_RING's rings, gsn's entry)
  gc=$(kv x3_gclean "$r")
  if [ "$ring" = 0 ] && [ "$inp" != gsn ]; then
    [ "$gc" = 1 ] || f "$inp: x3_gclean=$gc on a genesis with no NonceManager storage (want 1)"
    [ "$inp" = gpf ] || { v=$(kv x3_cov "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_cov=$v (want > 0: the first epoch read no ring slot or seen entry)"; }
  else
    [ "$gc" = 0 ] || f "$inp: x3_gclean=$gc on a genesis holding NonceManager storage (want 0)"
  fi
  echo "xe_x3: $inp: x3_gclean=$gc x3_cov=$(kv x3_cov "$r") x3_esk=$(kv x3_esk "$r")"
  # the expired-genesis token: on TL_NB_RING's expired rings (not evf's,
  # whose live entry's expiry is a block time the run may pass), never on
  # gsn's genesis or one the clean-genesis token covers
  ge=$(kv x3_gexp "$r")
  echo "xe_x3: $inp: x3_gexp=$ge x3_gxc=$(kv x3_gxc "$r") x3_gxp=$(kv x3_gxp "$r") x3_gxn=$(kv x3_gxn "$r")"
  case $inp in
    evt|evm|rpl)
      [ "$ge" = 1 ] || f "$inp: x3_gexp=$ge on an expired genesis ring (want 1)"
      v=$(kv x3_gxc "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_gxc=$v (want > 0: an epoch held every slot written since genesis)"
      v=$(kv x3_gxn "$r"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: x3_gxn=$v (want > 0: candidates' seen entries not read)" ;;
    evf) ;;
    *) [ "$ge" = 0 ] || f "$inp: x3_gexp=$ge (want 0)" ;;
  esac
  unset TL_XE_SHARD
  nb=$(ls -td "$W"/bin-*/ | head -1)nb-xe-xepipe$sfx
  in=$(echo "$out" | sed -n 's/^bench: input //p' | tail -1)
  [ -s "$in" ] || { f "$inp: no input"; continue; }
  "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.a" || f "$inp: TL_XE unset chain run failed"
  TL_XE=3 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.b" || f "$inp: TL_XE=3 arrival-order chain run failed"
  TL_XE=3 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.p" || f "$inp: TL_XE=3 chain run failed"
  [ -s "$W/$inp.a" ] || f "$inp: empty chain"
  # a TL_XE that names no mode: refused at the start (src-tl/xe/xe_nb.tl
  # xe_mode_env), not run as another mode
  if [ "$inp" = txg ]; then
    if TL_XE=5 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.bad" 2>&1; then f "$inp: TL_XE=5 (no mode) ran: $(grep -c '^B ' "$W/$inp.bad") blocks"
    elif grep -q '^xe: TL_XE=5 is not a mode (0-4): refused' "$W/$inp.bad"; then echo "xe_x3: $inp: TL_XE=5 (no mode) refused at the start"
    else f "$inp: TL_XE=5 (no mode) failed without the refusal: $(tail -n 2 "$W/$inp.bad" | tr '\n' ' ')"; fi
  fi
  if cmp -s "$W/$inp.a" "$W/$inp.b"; then echo "xe_x3: $inp: arrival order: chains identical ($(grep -c '^B ' "$W/$inp.a") blocks)"; else f "$inp: the TL_XE=3 TL_XE3_ARRIVAL=1 chain differs: $(cmp "$W/$inp.a" "$W/$inp.b" 2>&1 | head -1)"; fi
  if [ "$(kv x3_gen "$r")" = 0 ]; then
    cmp -s "$W/$inp.a" "$W/$inp.p" && echo "xe_x3: $inp: every transaction hot: chains identical" || f "$inp: every transaction hot, yet the TL_XE=3 chain differs"
  fi
  # TL_XE=4: the sealer's receipts; the chain is TL_XE=3's in both orders
  TL_XE=4 TL_XE4_TXR=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.q4" 2> /dev/null || f "$inp: TL_XE=4 chain run failed"
  grep '^[ASBR] ' "$W/$inp.q4" > "$W/$inp.q" || :
  x4b=$(grep '^RESULT blocks=' "$W/$inp.q4" | head -1 | tr ' ' '\n' | sed -n 's/^x4_blk=//p')
  if cmp -s "$W/$inp.p" "$W/$inp.q"; then echo "xe_x3: $inp: TL_XE=4: chain identical to TL_XE=3's (x4_blk=$x4b)"; else f "$inp: the TL_XE=4 chain differs from TL_XE=3's: $(cmp "$W/$inp.p" "$W/$inp.q" 2>&1 | head -1)"; fi
  [ -n "$x4b" ] && [ "$x4b" -gt 0 ] || f "$inp: TL_XE=4: the sealer sealed no block (x4_blk=$x4b)"
  # the ring loaded once and exact: no fill read where no cache drop happened
  x4r=$(grep '^RESULT blocks=' "$W/$inp.q4" | head -1)
  # (only with the clean-genesis token: a genesis holding NonceManager
  # storage may hold a seen entry no slot holds, gsn's; low: its failing
  # transactions run in the general segment, whose ring slots the next
  # block's fill reads)
  if [ "$decoy" = 0 ] && [ "$ring" = 0 ] && [ "$inp" != gsn ] && [ "$low" = 0 ]; then
    [ "$(kv x4_cov "$x4r")" -gt 0 ] && [ "$(kv x3_rfill_n "$x4r")" = 0 ] && echo "xe_x3: $inp: TL_XE=4: ring covered (x4_cov=$(kv x4_cov "$x4r") x4_load_us=$(kv x4_load_us "$x4r"), no fill read)" || f "$inp: TL_XE=4: ring not covered (x4_cov=$(kv x4_cov "$x4r") x3_rfill_n=$(kv x3_rfill_n "$x4r"))"
  fi
  TL_XE=4 TL_XE4_TXR=1 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.qb" || f "$inp: TL_XE=4 arrival-order chain run failed"
  cmp -s "$W/$inp.b" "$W/$inp.qb" && echo "xe_x3: $inp: TL_XE=4 arrival order: chain identical" || f "$inp: the TL_XE=4 arrival-order chain differs"
  # TL_X3_COV=1 (src-tl/xe/xe_x3r.tl): TL_XE=3 with the ring loaded whole
  # once an epoch, strict (TL_X3_STRICT=1: a fill read once covered counts
  # in x3r_bad, which must be 0);
  # the chain TL_XE=3's in both orders, and with no cache drop covered with
  # no fill read
  TL_XE=3 TL_X3_COV=1 TL_X3_STRICT=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.c3" 2> /dev/null || f "$inp: TL_X3_COV=1 chain run failed"
  grep '^[ASBR] ' "$W/$inp.c3" > "$W/$inp.c" || :
  cmp -s "$W/$inp.p" "$W/$inp.c" && echo "xe_x3: $inp: TL_X3_COV=1: chain identical to TL_XE=3's" || f "$inp: the TL_X3_COV=1 chain differs from TL_XE=3's: $(cmp "$W/$inp.p" "$W/$inp.c" 2>&1 | head -1)"
  c3r=$(grep '^RESULT blocks=' "$W/$inp.c3" | head -1)
  [ "$(kv x3r_bad "$c3r")" = 0 ] || f "$inp: TL_X3_COV=1 strict: x3r_bad=$(kv x3r_bad "$c3r") (a fill read once covered, or the load gave up)"
  if [ "$decoy" = 0 ] && [ "$(kv x3_gclean "$c3r")" = 1 ]; then
    # a hot transaction that reverts runs again in the general segment, and
    # x3_after syncs the ring slot it wrote from the node (x3_ring_sync: the
    # slot and its seen value, two reads): low's reverts
    rv=$(kv x3_rev "$c3r"); [ -n "$rv" ] || rv=0
    rf=$(kv x3_rfill_n "$c3r")
    [ "$(kv x3r_cov "$c3r")" = 1 ] && [ -n "$rf" ] && [ "$rf" -le $((2 * rv)) ] && echo "xe_x3: $inp: TL_X3_COV=1: ring covered (x3r_us=$(kv x3r_us "$c3r"), fill reads $rf: the ring syncs of x3_rev=$rv reverted hot transactions)" || f "$inp: TL_X3_COV=1: ring not covered (x3r_cov=$(kv x3r_cov "$c3r") x3_rfill_n=$rf, at most 2 x3_rev=$rv)"
  fi
  TL_XE=3 TL_X3_COV=1 TL_X3_STRICT=1 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.cb" || f "$inp: TL_X3_COV=1 arrival-order chain run failed"
  cmp -s "$W/$inp.b" "$W/$inp.cb" && echo "xe_x3: $inp: TL_X3_COV=1 arrival order: chain identical" || f "$inp: the TL_X3_COV=1 arrival-order chain differs"
  case $inp in
    txg|mix)
      TL_XE=4 TL_XE4_CANARY=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.qc" || :
      if cmp -s "$W/$inp.p" "$W/$inp.qc"; then f "$inp: the canary TL_XE4_CANARY=1 did not change the chain"; else echo "xe_x3: $inp: canary TL_XE4_CANARY=1 caught"; fi ;;
  esac
  if [ "$inp" = evf ]; then
    # coverage claimed without the load: the live slot's seen entry is missed
    TL_XE=4 TL_XE4_CANARY=2 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.qc" || :
    if cmp -s "$W/$inp.p" "$W/$inp.qc"; then f "$inp: the canary TL_XE4_CANARY=2 did not change the chain"; else echo "xe_x3: $inp: canary TL_XE4_CANARY=2 caught"; fi
  fi
  if [ "$inp" = mix ]; then
    # the sealer 3 ms late on every request: blocks' FIN posts reach it before their HOT is read
    TL_XE=4 TL_XE4_TXR=1 TL_XE4_LAG=3000 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.ql" || f "$inp: TL_XE=4 TL_XE4_LAG chain run failed"
    cmp -s "$W/$inp.p" "$W/$inp.ql" && echo "xe_x3: $inp: TL_XE=4 with a late sealer: chain identical" || f "$inp: TL_XE=4 with a late sealer: the chain differs"
    TL_XE=4 TL_XE4_TXR=1 TL_XE4_LAG=3000 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.ql" || f "$inp: TL_XE=4 TL_XE4_LAG arrival-order chain run failed"
    cmp -s "$W/$inp.b" "$W/$inp.ql" && echo "xe_x3: $inp: TL_XE=4 with a late sealer, arrival order: chain identical" || f "$inp: TL_XE=4 with a late sealer, arrival order: the chain differs"
  fi
  if [ "$inp" = mix ] || [ "$inp" = t15mix ]; then
    ra=$(TL_XE=3 TL_XE3_ARRIVAL=1 "$nb" $bms $feed 0 0 0 0 0 1 0 < "$in" 2> /dev/null | grep '^RESULT blocks=')
    echo "xe_x3: $inp: arrival order: x3_hot=$(kv x3_hot "$ra") x3_gen=$(kv x3_gen "$ra") x3_fill=$(kv x3_fill "$ra") x3_inv=$(kv x3_inv "$ra") x3_ring=$(kv x3_ring "$ra") x3_why=$(kv x3_why "$ra")"
    [ "$(kv x3_hot "$r")" -gt "$(kv x3_hot "$ra")" ] || f "$inp: hot first ran $(kv x3_hot "$r") hot, arrival order $(kv x3_hot "$ra")"
    v=$(kv x3_ring "$ra"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: arrival order x3_ring=$v (want > 0)"
  fi
  # TL_XE_SHARD: the chain TL_XE=3's for every P, in both orders and under TL_XE=4
  shp="2 4 6"
  case $inp in txg|mix|low|evf|rpl) shp="2 3 4 6 8" ;; esac
  for P in $shp; do
    TL_XE=3 TL_XE_SHARD=$P "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.s4" 2> /dev/null || f "$inp: TL_XE_SHARD=$P chain run failed"
    grep '^[ASBR] ' "$W/$inp.s4" > "$W/$inp.s" || :
    sr=$(grep '^RESULT blocks=' "$W/$inp.s4" | head -1)
    shk="xsh_p=$(kv xsh_p "$sr") xsh_tx=$(kv xsh_tx "$sr") xsh_def=$(kv xsh_def "$sr") xsh_def_ok=$(kv xsh_def_ok "$sr") xsh_rnd=$(kv xsh_rnd "$sr") xsh_pfx=$(kv xsh_pfx "$sr") xsh_pre=$(kv xsh_pre "$sr") xsh_bar_us=$(kv xsh_bar_us "$sr") xsh_a_us=$(kv xsh_a_us "$sr") xsh_merge_us=$(kv xsh_merge_us "$sr") xsh_fb_us=$(kv xsh_fb_us "$sr") xsh_ns_tx=$(kv xsh_ns_tx "$sr") xsh_skip=$(kv xsh_skip "$sr") defers shape/bal/zero/hash/other=$(kv xsh_d_shape "$sr")/$(kv xsh_d_bal "$sr")/$(kv xsh_d_zero "$sr")/$(kv xsh_d_hash "$sr")/$(kv xsh_d_other "$sr") xsh_sticky=$(kv xsh_sticky "$sr") xsh_cap=$(kv xsh_cap "$sr") xsh_why=$(kv xsh_why "$sr")"
    if cmp -s "$W/$inp.p" "$W/$inp.s"; then echo "xe_x3: $inp: TL_XE_SHARD=$P: chain identical to TL_XE=3's ($shk)"; else f "$inp: TL_XE_SHARD=$P: the chain differs from TL_XE=3's: $(cmp "$W/$inp.p" "$W/$inp.s" 2>&1 | head -1) ($shk)"; fi
    [ "$(kv xsh_p "$sr")" = "$P" ] || f "$inp: TL_XE_SHARD=$P: the shards did not run (xsh_p=$(kv xsh_p "$sr"))"
    v=$(kv xsh_tx "$sr"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: TL_XE_SHARD=$P: the shards ran no transaction (xsh_tx=$v)"
    case $inp in
      txg) [ "$(kv xsh_def "$sr")" = 0 ] || f "$inp: TL_XE_SHARD=$P: a conflict-free input deferred $(kv xsh_def "$sr") positions" ;;
      low) d=$(kv xsh_def "$sr"); dk=$(kv xsh_def_ok "$sr")
           [ -n "$d" ] && [ -n "$dk" ] && [ "$dk" -gt 0 ] && [ "$d" -gt "$dk" ] || f "$inp: TL_XE_SHARD=$P: want deferred positions that succeed and that fail on the serial kernel (xsh_def=$d xsh_def_ok=$dk)"
           # a block flagging every few positions reaches the flag cap
           # (xe_shard.tl xsd_cap, 8 a block): its rest on the serial kernel,
           # the chain still TL_XE=3's (above)
           v=$(kv xsh_cap "$sr"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: TL_XE_SHARD=$P: no block reached the flag cap (xsh_cap=$v)"
           v=$(kv xsh_d_bal "$sr"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "$inp: TL_XE_SHARD=$P: no deferral counted for the balance (xsh_d_bal=$v)" ;;
    esac
  done
  TL_XE=4 TL_XE4_TXR=1 TL_XE_SHARD=4 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.s" || f "$inp: TL_XE=4 TL_XE_SHARD=4 chain run failed"
  cmp -s "$W/$inp.p" "$W/$inp.s" && echo "xe_x3: $inp: TL_XE=4 TL_XE_SHARD=4: chain identical" || f "$inp: TL_XE=4 TL_XE_SHARD=4: the chain differs from TL_XE=3's"
  TL_XE=3 TL_XE3_ARRIVAL=1 TL_XE_SHARD=4 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.s" || f "$inp: TL_XE_SHARD=4 arrival-order chain run failed"
  cmp -s "$W/$inp.b" "$W/$inp.s" && echo "xe_x3: $inp: TL_XE_SHARD=4 arrival order: chain identical" || f "$inp: TL_XE_SHARD=4 arrival order: the chain differs"
  # the always-defer canary: every position on the serial kernel, the chain unchanged
  TL_XE=3 TL_XE_SHARD=4 TL_XE_SHARD_CANARY=1 "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" > "$W/$inp.s4" 2> /dev/null || f "$inp: TL_XE_SHARD_CANARY=1 chain run failed"
  grep '^[ASBR] ' "$W/$inp.s4" > "$W/$inp.s" || :
  sr=$(grep '^RESULT blocks=' "$W/$inp.s4" | head -1)
  if cmp -s "$W/$inp.p" "$W/$inp.s" && [ "$(kv xsh_tx "$sr")" = 0 ] && [ "$(kv xsh_def "$sr")" -gt 0 ]; then echo "xe_x3: $inp: TL_XE_SHARD_CANARY=1 (every position deferred): chain identical (xsh_def=$(kv xsh_def "$sr") xsh_tx=0)"; else f "$inp: TL_XE_SHARD_CANARY=1: want TL_XE=3's chain with every position deferred (xsh_tx=$(kv xsh_tx "$sr") xsh_def=$(kv xsh_def "$sr"))"; fi
  cans=
  case $inp in mix) cans="TL_XE3_CANARY=1 TL_XE_CANARY=1" ;; rpl|gcl|gpf) cans="TL_XE3_CANARY=2" ;; gsn) cans="TL_XE3_CANARY=3 TL_XE3_CANARY=4" ;; esac
  if [ -n "$cans" ]; then
    for c in $cans; do
      env TL_XE=3 TL_XE3_ARRIVAL=1 $c "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.c" || :
      if cmp -s "$W/$inp.a" "$W/$inp.c"; then f "$inp: the canary $c did not change the arrival-order chain"; else echo "xe_x3: $inp: arrival order: canary $c caught"; fi
      env TL_XE=3 $c "$nb" $bms $feed 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$inp.c" || :
      if cmp -s "$W/$inp.p" "$W/$inp.c"; then f "$inp: the canary $c did not change the chain"; else echo "xe_x3: $inp: canary $c caught"; fi
    done
  fi
done
unset NB_MAXTX NB_DECOY TL_NB_RING TL_NB_RING_LIVE TL_NB_NOACCT TL_XE3_COLD TL_XE_ACCTS TL_FULL_R3 TL_XE3_R3E_N
[ $fail = 0 ] && echo "xe_x3: ok" || { echo "xe_x3: FAILED"; exit 1; }

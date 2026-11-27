#!/bin/sh
# The offline block builder bench (scripts/node-build/bench.sh) at a small
# size: 600 accounts, 3 transfers each, 600 arriving before each block, one
# sender recovery worker. Every transfer must be built into a block
# (txs=1800, nothing struck or left), every block must become the tip
# (all_built=1), the recovery worker must give senders (rcw_hit > 0),
# and the full-state validator importing the built chain from genesis as a
# follower must check every block's state root (check all_ok=1).
# Then the same pipelined (PIPE=2: the selection in its own process,
# conflict groups for two TL_PAR workers executing the build, deferred
# sealing), with the same checks, and the provisional chain of deferred
# sealing (docs/ARCHITECTURE.md "Deferred sealing"), every run's chain
# imported with its roots checked:
#  - BH=1, the sealer napping up to 20 ms a block (NB_SEAL_LAG): half the
#    transfers read the parent's hash (BLOCKHASH, the EIP-2935 history
#    contract) while the executor has only a provisional one, so blocks
#    must be built again once the sealer publishes it (k_retry > 0);
#    and BH=2 pipelined without the sealer (SEAL=0);
#  - fuzz: BH=2 (depths 0 to 259) over 150 blocks of 40 transfers with
#    the sealer napping at random (NB_SEAL_LAG, NB_SEAL_SEED) and every 3rd
#    provisional block given up for a sibling with half its transactions
#    (NB_REORG; k_reorg > 0, the rest cut and built later);
#  - the sealer crashing before block 5 (NB_SEAL_KILL) or failing to seal
#    it (NB_SEAL_BAD): the executor must stop (nb fail cod=99, all_built=0,
#    k_dead=1 for the crash) rather than wait or build on a hash it lacks,
#    and the chain it printed (the sealed blocks 1 to 4) must import.
# Cold: 32,000 transfers in the pool before the first block (FEED=0) and a
# 20 ms build deadline (NB_BUILD_MS). Until a build was measured the
# selection takes at most 4,096 (propose.tl PR_COLD: the first block's
# cap=4096), so the next builds measure their cost and fill the deadline
# (max_txs of tens to hundreds). Before, the first selection took the whole
# pool, its setup spent the deadline, the block sealed one transaction,
# which measures nothing, and every later block did the same (max_txs=1).
# And warm (TL_WARM_BUILD=1, two TL_PAR workers): the builds executed by
# the persistent workers (node/vpx.tl, wm_hands > 0, none refused), with
# the same checks.
# Expiring: 0x76 transfers on expiring nonces (MIX kind 4, txgen's tip20
# load), which share one nonce lane (propose.tl's loose lane). Every block
# takes the whole lane, and placing the next block's arrivals must meet
# about one entry each (lwalk <= 4 an arrival): a block's included entries
# stay linked until a selection passes them, and when pr_link_to walked
# past them from the lane's end, each arrival met all of them (lwalk
# ~360,000 for 1,800 transfers here; a third of an offline build of 80,000).
# Seen: expiring transfers with replay-hash twins, finalization two blocks
# behind, node/sel_seen.tl's marks off, on and its canary (below).
# Precls: pre-classified entries (node/pre_cls.tl, pre_take.tl) off, on and
# its canary (below).
# usage: tests/node/build_bench/run.sh <tlc>   (a stdin build0 like seed/tlc)
# env: BUILD_BENCH_ONLY (run only the scenarios whose name contains it)
set -eu
TL0C=$1
export TL0C
# Optional diagnostic capture: a NEW absolute directory outside this checkout.
# Copy only named raw receipts and inputs, never the compiled bin-* cache.
keep=${BUILD_BENCH_KEEP_OUT:-}
if [ -n "$keep" ]; then
  case $keep in /*) ;; *) echo "build_bench: KEEP_OUT must be absolute" >&2; exit 2 ;; esac
  leaf=$(basename "$keep")
  case $leaf in .|..|/) echo "build_bench: invalid KEEP_OUT root" >&2; exit 2 ;; esac
  parent=$(cd "$(dirname "$keep")" && pwd -P)
  keep=$parent/$leaf
  root=$(cd "$(dirname "$0")/../../.." && pwd -P)
  case $keep in "$root"|"$root"/*) echo "build_bench: KEEP_OUT must be outside checkout" >&2; exit 2 ;; esac
  # mkdir (without -p) also refuses an existing directory or dangling symlink.
  mkdir -m 700 "$keep"
fi
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
scenario=0
capture() {
  [ -n "$keep" ] || return 0
  printf '%s\n' "$n" > "$d/name"
  [ "$(printf '%s\n' "$o" | wc -c)" -le 33554432 ] || { echo "build_bench: capture log exceeds 32 MiB" >&2; exit 1; }
  printf '%s\n' "$o" > "$d/bench.log"
  printf '%s\n' "$rc" > "$d/exit_code"
  for f in "$W/out" "$W/err" "$W/chain.raw" "$W/chain" "$W/check" "$W/check.err" "$W/genesis.json" "$W"/in-*; do
    [ -f "$f" ] || continue
    # Refuse oversized evidence rather than silently truncating it.
    [ "$(wc -c < "$f")" -le 33554432 ] || { echo "build_bench: capture exceeds 32 MiB: $f" >&2; exit 1; }
    cp "$f" "$d/$(basename "$f")"
  done
}
fail=0
S=${SIGNERS:-4}
skip=0
run() { # run <name> <env...>: the bench's output in $o
  n=$1; shift
  skip=0
  case $n in *"${BUILD_BENCH_ONLY:-}"*) ;; *) skip=1; return 0 ;; esac
  scenario=$((scenario + 1))
  if [ -n "$keep" ]; then
    d=$keep/$(printf '%02d' "$scenario")
    mkdir "$d"
    printf '%s\n' "W=$W" RCW=1 CHECK=1 "SIGNERS=$S" "$@" > "$d/settings"
  fi
  if o=$(env W=$W RCW=1 CHECK=1 SIGNERS=$S "$@" sh scripts/node-build/bench.sh 2>&1); then rc=0; else rc=$?; fi
  capture
  [ "$rc" = 0 ] || { echo "$o"; echo "build_bench: FAIL ($n: bench)"; exit 1; }
  echo "== $n"; echo "$o"
}
want() { # want <name> <pattern>
  [ $skip = 0 ] || return 0
  if echo "$o" | grep -q "$2"; then
    [ -z "$keep" ] || printf 'PASS %s\n' "$1" >> "$d/assertions.log"
  else
    echo "$1: FAIL"; fail=1
    [ -z "$keep" ] || printf 'FAIL %s\n' "$1" >> "$d/assertions.log"
  fi
}
B='ACCOUNTS=600 PER=3 FEED=600'
run sequential $B
want builder '^RESULT blocks=[0-9]* txs=1800 .* all_built=1 .* rcw_hit=[1-9][0-9]* skip=0 cut=0 left=0$'
want check '^RESULT check all_ok=1 blocks=[1-9]'
run pipelined $B PIPE=2 PAR=2 TL_PAR_MIN=1
want "pipelined builder" '^RESULT pipe=2 blocks=[0-9]* txs=1800 .* all_built=1 .* sealer=1 .* k_slow=0 k_retry=[0-9]* k_bad=0 .* rcw_hit=[1-9][0-9]* skip=0 cut=0 left=0 par_blocks=[1-9]'
want "pipelined check" '^RESULT check all_ok=1 blocks=[1-9]'
run cold ACCOUNTS=4000 PER=8 FEED=0 BLOCKS=8 NB_BUILD_MS=20 VERBOSE=1
want "cold cap" '^nb  blk=1 .* cap=4096$'
want "cold builder" '^RESULT blocks=8 .* max_txs=[1-9][0-9]'
want "cold check" '^RESULT check all_ok=1 blocks=8$'
run warm $B PAR=2 TL_PAR_MIN=1 TL_PAR_TIME=1 TL_WARM_BUILD=1
want "warm builder" '^RESULT blocks=[0-9]* txs=1800 .* all_built=1 .* skip=0 cut=0 left=0 .* wm_hands=[1-9][0-9]* wm_miss=0 '
want "warm check" '^RESULT check all_ok=1 blocks=[1-9]'
run expiring $B MIX="0 0 0 0 1" VALID=25
want "expiring builder" '^RESULT blocks=[0-9]* txs=1800 .* all_built=1 .* skip=0 cut=0 left=0$'
want "expiring check" '^RESULT check all_ok=1 blocks=[1-9]'
if [ $skip = 0 ]; then
  lw=$(echo "$o" | sed -n 's/^RESULT blocks=.* txs=\([0-9]*\) .* lwalk=\([0-9]*\) .*/\1 \2/p')
  if [ -n "$lw" ] && [ "${lw#* }" -le $((4 * ${lw% *})) ]; then echo "expiring lane walk: ok (txs lwalk: $lw)"
  else echo "expiring lane walk: FAIL (txs lwalk: ${lw:-none}, want lwalk <= 4 txs)"; fail=1; fi
fi
# Seen marks (node/sel_seen.tl, propose.tl pr_seen): expiring transfers and
# twins (drivers/node_load.tl kind 9: a second transaction with the first's
# replay hash and another hash, as a malleated copy, fed with the next
# block's arrivals; 200 a block) built with finalization two blocks behind
# (NB_FIN_LAG=2), so the builder meets its own included entries and the
# twins while the blocks that marked them are not finalized, each entry
# stamped with the finalized tip at its feed: with the marks off
# (TL_SEL_SEEN=0), on (1) and the canary (2: answers without consulting
# the marks). On must build off's chain (every block's bytes:
# transactions, receipts and state roots, imported and checked) with off's
# selections (nbs: taken, skipped as replayed or expired, struck, the
# mempool's size), answer candidates without the read (xmf > 0) and read
# for the ones a block above their stamp marked (xmr > 0); the canary must
# differ from off. RCW=0: each selection recovers the senders it lacks, so
# what a block takes does not hang on when a recovery worker got to its
# arrivals (with one, off and off differ from block 2 on).
for m in 0 1 2; do
  run "seen $m" ACCOUNTS=600 PER=3 FEED=200 RCW=0 MIX="0 0 0 0 1" VALID=25 TWINS=1 NB_FIN_LAG=2 NB_SELLOG=1 TL_SEL_SEEN=$m
  [ $skip = 0 ] || continue
  want "seen $m check" '^RESULT check all_ok=1 blocks=[1-9]'
  sed -n 's/^\(nbs .*\) rd=.*/\1/p' "$W/out" > "$W/seen$m.sel"
  grep '^[BR] ' "$W/chain.raw" > "$W/seen$m.chain" || :
  echo "$o" | grep '^RESULT blocks=' > "$W/seen$m.res" || :
done
if [ -s "$W/seen0.sel" ] && [ -s "$W/seen1.sel" ] && [ -s "$W/seen2.sel" ]; then
  sf=$(sed -n 's/.* xmf=\([0-9]*\) xmr=\([0-9]*\) .*/\1 \2/p' "$W/seen1.res")
  echo "seen: on/off $(wc -l < "$W/seen1.sel") selections, $(grep -c '^B ' "$W/seen1.chain") blocks; on's xmf xmr: ${sf:-none}"
  if cmp -s "$W/seen0.sel" "$W/seen1.sel" && cmp -s "$W/seen0.chain" "$W/seen1.chain" && [ -n "$sf" ] && [ "${sf% *}" -gt 0 ] && [ "${sf#* }" -gt 0 ]; then echo "seen on = off: ok"
  else echo "seen on = off: FAIL"; diff "$W/seen0.sel" "$W/seen1.sel" | head -5; fail=1; fi
  if cmp -s "$W/seen0.sel" "$W/seen2.sel" && cmp -s "$W/seen0.chain" "$W/seen2.chain"; then echo "seen canary: FAIL (the canary built off's chain and selections)"; fail=1
  else echo "seen canary: ok (caught: $(diff "$W/seen0.sel" "$W/seen2.sel" | grep -c '^>') selections differ)"; fi
fi
# Pre-classified entries (node/pre_cls.tl and pre_take.tl: propose.tl
# pr_classify takes the block the split mempool process's admission made,
# drivers/node_build.tl nb_pcls making each as admission would): a mix of
# txgen's expiring transfers naming their fee token (node_load kind 8: the
# shape that gets a block), every 25th of them with a gas limit with a
# leading zero (scripts/node-build/noncanon.py: refused, no block), and entries
# that must be classified as before: EIP-1559, 0x76 on the protocol nonce
# and on 2D nonce keys, expiring ones without a fee token, sponsored ones
# and sponsored expiring twins (kind 9), plus every 5th block made under the
# fork before (a fork boundary between admission and selection). Off
# (TL_PRECLS=0: the blocks made, none taken), on (1) and the canary (2: a
# taken entry's gas limit one higher). On must build off's chain (every block's bytes,
# imported and checked) with off's selections and the same classification
# of every entry (nbs cls=: a hash over every field pr_classify set, per
# block), take blocks (pct > 0) and pass over the other fork's (pcf > 0);
# the canary must differ from off.
for m in 0 1 2; do
  run "precls $m" ACCOUNTS=600 PER=4 FEED=300 RCW=0 MIX="1 1 1 0 1 0" XMIX="0 1 6" TWINS=1 NONCANON=25 VALID=25 NB_SELLOG=1 TL_PRECLS=$m
  [ $skip = 0 ] || continue
  [ $m = 2 ] || want "precls $m check" '^RESULT check all_ok=1 blocks=[1-9]'
  sed -n 's/^\(nbs .*\) rd=.*/\1/p' "$W/out" > "$W/pc$m.sel"
  grep '^[BR] ' "$W/chain.raw" > "$W/pc$m.chain" || :
  echo "$o" | grep '^RESULT blocks=' > "$W/pc$m.res" || :
done
if [ -s "$W/pc0.sel" ] && [ -s "$W/pc1.sel" ] && [ -s "$W/pc2.sel" ]; then
  pt=$(sed -n 's/.* pcm=\([0-9]*\) pct=\([0-9]*\) pcf=\([0-9]*\).*/\1 \2 \3/p' "$W/pc1.res")
  echo "precls: on/off $(wc -l < "$W/pc1.sel") selections, $(grep -c '^B ' "$W/pc1.chain") blocks; on's pcm pct pcf: ${pt:-none}"
  set -- $pt 0 0 0
  if cmp -s "$W/pc0.sel" "$W/pc1.sel" && cmp -s "$W/pc0.chain" "$W/pc1.chain" && [ "$2" -gt 0 ] && [ "$3" -gt 0 ]; then echo "precls on = off: ok"
  else echo "precls on = off: FAIL"; diff "$W/pc0.sel" "$W/pc1.sel" | head -5; fail=1; fi
  if cmp -s "$W/pc0.sel" "$W/pc2.sel" && cmp -s "$W/pc0.chain" "$W/pc2.chain"; then echo "precls canary: FAIL (it built off's chain, selections and classifications)"; fail=1
  else echo "precls canary: ok (caught: $(diff "$W/pc0.sel" "$W/pc2.sel" | grep -c '^>') selection lines differ)"; fi
fi
run "parent hash" $B BH=1 PIPE=1 NB_SEAL_LAG=20000
want "parent hash builder" '^RESULT pipe=1 blocks=[0-9]* txs=1800 .* all_built=1 .* k_retry=[1-9][0-9]* k_bad=0 k_reorg=0 k_dead=0 .* skip=0 cut=0 left=0'
want "parent hash check" '^RESULT check all_ok=1 blocks=[1-9]'
run "unsealed depths" $B BH=2 PIPE=1 SEAL=0
want "unsealed depths builder" '^RESULT pipe=1 blocks=[0-9]* txs=1800 .* all_built=1 .* skip=0 cut=0 left=0'
want "unsealed depths check" '^RESULT check all_ok=1 blocks=[1-9]'
run fuzz ACCOUNTS=600 PER=10 FEED=40 BH=2 PIPE=2 PAR=2 TL_PAR_MIN=1 NB_SEAL_LAG=3000 NB_SEAL_SEED=${SEED:-1} NB_REORG=3
want "fuzz builder" '^RESULT pipe=2 blocks=[0-9]* txs=6000 .* all_built=1 .* k_bad=0 k_reorg=[1-9][0-9]* k_dead=0 .* skip=0 cut=[0-9]* left=0'
want "fuzz check" '^RESULT check all_ok=1 blocks=[1-9][0-9][0-9]'
run crash ACCOUNTS=600 PER=3 FEED=200 BH=2 PIPE=1 NB_SEAL_KILL=5
want "crash stop" '^nb fail blk=[0-9]* cod=99'
want "crash builder" '^RESULT pipe=1 .* all_built=0 .* k_dead=1 '
want "crash check" '^RESULT check all_ok=1 blocks=4$'
run "bad seal" ACCOUNTS=600 PER=3 FEED=200 BH=2 PIPE=2 PAR=2 TL_PAR_MIN=1 NB_SEAL_BAD=5
want "bad seal stop" '^nb fail blk=[0-9]* cod=99'
want "bad seal builder" '^RESULT pipe=2 .* all_built=0 .* k_bad=[1-9][0-9]* k_reorg=0 k_dead=0 '
want "bad seal check" '^RESULT check all_ok=1 blocks=4$'
[ $fail = 0 ] && echo "build_bench: ok"
exit $fail

#!/bin/sh
# TL_XE=3 (src-tl/xe/xe_x3.tl, docs/engine/xe_x3.md): the xe pipeline's
# leader runs each block's leading hot segment on the xe kernel over the
# selection's XR records, writes its final values into the node state and
# executes the rest (the general segment) through the pipeline's seam;
# the kernel's arenas stay a cache of the node state across blocks. The
# offline builder (scripts/node-build/bench.sh XE_PIPE=1 XE=3: a
# STATE_FILES=xe build proposing through src-tl/xe/xe_pipe.tl) builds each
# input with TL_XE unset and with TL_XE=3: the chains (the funding lines,
# then B <n> <hash> and R <block RLP> per block: a block hash covers its
# state, receipts and transactions roots, bloom and gas) must be byte for
# byte the same, the full validator must import the TL_XE=3 chain with
# every root checked ("RESULT check all_ok=1"), and the TL_XE=3 run must
# have run the kernel (x3_hot > 0).
# Inputs:
#   txg    TXG=1, txgen's tip20 preset: every transaction hot (x3_gen=0)
#   mix    MIX "1 1 1 1 30 1": EIP-1559, protocol-nonce, 2D-nonce, fresh,
#          expiring (the fee token left to the call's) and fee-token
#          transfers among the same accounts, so general transactions
#          follow hot ones in blocks (x3_gen > 0), write the accounts later
#          hot segments read (x3_inv > 0) and advance the nonce ring the
#          kernel caches (x3_ring > 0); some fail and are retried, so blocks
#          are executed more than once
#   memo   TXG=1 ZMIX="0 1 0 0": every call transferWithMemo (its
#          TransferWithMemo log in the hot receipts)
#   decoy  txg with NB_DECOY=3 (a decoy proposal on the same parent in
#          another view before every third block, never finalized): the
#          cache is dropped and filled again (x3_drop > 0)
#   cut    txg with a block gas limit of 2,000,000: the
#          block ends inside the hot segment (x3_cut > 0), the rest back to
#          the queue
# Canaries, each must change the mix chain: TL_XE3_CANARY=1 (the general
# segment's invalidation skipped) and TL_XE_CANARY=1 (one balance the kernel
# writes one higher).
# usage: tests/node/xe_x3/run.sh <tlc>   (from the repository root; tlc a
#        stdin build0 like seed/tlc, used as TL0C when TL0C is unset)
# env: W (a work dir to keep; default temporary), XE_ONLY (inputs whose
#      name contains it)
set -eu
TLC=$1
TL0C=${TL0C:-$TLC}
export TL0C
if [ -n "${W:-}" ]; then mkdir -p "$W"; else W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; fi
fail=0
f() { echo "xe_x3: $*"; fail=1; }
kv() { echo "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
B='ACCOUNTS=800 PER=2 FEED=0 RCW=0 BMS=500 NB_MAXTX=150 SIGNERS=4'
R=
one() { # one <name> <env...>: the TL_XE=3 build checked, then the chains compared
  n=$1; shift
  R=
  case $n in *"${XE_ONLY:-}"*) ;; *) return 0 ;; esac
  # a work dir per input (its signed input the only one there), the
  # binaries built once (bench.sh keys them by the sources)
  w=$W/$n; mkdir -p "$w"
  for d in "$W"/*/bin-*; do [ -d "$d" ] && [ ! -e "$w/$(basename "$d")" ] && cp -r "$d" "$w/"; break; done
  out=$(env "$@" W=$w XE_PIPE=1 XE=3 CHECK=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$n: bench failed: $(echo "$out" | tail -3)"; return 0; }
  r=$(echo "$out" | grep '^RESULT blocks=' | head -1)
  echo "$out" | grep -q '^RESULT check all_ok=1' || f "$n: the validator did not import the TL_XE=3 chain: $(echo "$out" | grep '^RESULT check')"
  echo "xe_x3: $n: $(echo "$out" | grep '^RESULT check') x3_hot=$(kv x3_hot "$r") x3_gen=$(kv x3_gen "$r") x3_fill=$(kv x3_fill "$r") x3_inv=$(kv x3_inv "$r") x3_ring=$(kv x3_ring "$r") x3_drop=$(kv x3_drop "$r") x3_cut=$(kv x3_cut "$r") x3_rev=$(kv x3_rev "$r") ns/tx fill=$(kv x3_fill_ns "$r") kernel=$(kv x3_k_ns "$r") emit=$(kv x3_emit_ns "$r") general=$(kv x3_gen_ns "$r")"
  [ "$(kv all_built "$r")" = 1 ] && [ "$(kv left "$r")" = 0 ] || f "$n: not every block built: $r"
  ht=$(kv x3_hot "$r"); [ -n "$ht" ] && [ "$ht" -gt 0 ] || f "$n: the kernel ran no transaction"
  nb=$(ls -td "$w"/bin-*/ | head -1)nb-xe-xepipe; in=$(ls "$w"/in-* | head -1)
  a="$W/$n.a"; b="$W/$n.b"
  env "$@" "$nb" 500 0 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$a" || f "$n: TL_XE unset chain run failed"
  env "$@" TL_XE=3 "$nb" 500 0 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$b" || f "$n: TL_XE=3 chain run failed"
  [ -s "$a" ] || f "$n: empty chain"
  if cmp -s "$a" "$b"; then echo "xe_x3: $n: chains identical ($(grep -c '^B ' "$a") blocks)"; else f "$n: the TL_XE=3 chain differs: $(cmp "$a" "$b" 2>&1 | head -1)"; fi
  if [ "$n" = mix ]; then
    for c in TL_XE3_CANARY TL_XE_CANARY; do
      env "$@" TL_XE=3 $c=1 "$nb" 500 0 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/$n.c" || :
      if cmp -s "$a" "$W/$n.c"; then f "$n: the canary $c did not change the chain"; else echo "xe_x3: $n: canary $c caught"; fi
    done
  fi
  R=$r
}
one txg $B TXG=1 VALID=25
if [ -n "$R" ]; then g=$(kv x3_gen "$R"); [ "$g" = 0 ] || f "txg: x3_gen=$g, every transaction should be hot"; fi
one mix ACCOUNTS=600 PER=3 FEED=0 RCW=0 BMS=500 NB_MAXTX=150 SIGNERS=4 MIX="1 1 1 1 30 1" VALID=25
if [ -n "$R" ]; then
  for k in x3_gen x3_inv x3_ring; do v=$(kv $k "$R"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "mix: $k=$v (want > 0)"; done
fi
one memo $B TXG=1 VALID=25 ZMIX="0 1 0 0"
one decoy $B TXG=1 VALID=25 NB_DECOY=3
if [ -n "$R" ]; then v=$(kv x3_drop "$R"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "decoy: x3_drop=$v (want > 0)"; fi
one cut $B TXG=1 VALID=25 GAS_LIMIT=2000000
if [ -n "$R" ]; then v=$(kv x3_cut "$R"); [ -n "$v" ] && [ "$v" -gt 0 ] || f "cut: x3_cut=$v (want > 0)"; fi
[ $fail = 0 ] && echo "xe_x3: ok" || { echo "xe_x3: FAILED"; exit 1; }

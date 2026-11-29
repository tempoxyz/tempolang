#!/bin/sh
# The xe kernel inside the offline builder (src-tl/xe/xe_nb.tl, TL_XE=1)
# against the builder without it: on the same signed input, the chain the
# builder prints (scripts/node-build/bench.sh's chain mode: the funding
# lines, then B <n> <hash> and R <block RLP> per block) must be byte for
# byte the same with TL_XE unset and with TL_XE=1. A block hash covers the
# state root, receipts root, transactions root, bloom and gas used, so the
# same lines are the same roots, receipts and seal. Three inputs:
#   txg   TXG=1: txgen's tip20 preset as the scoreboard signs it (the fee
#         token named); every transaction xe's (xe_pass=0)
#   exp   MIX "0 0 0 0 1": 0x76 transfers on expiring nonces, the fee token
#         left to the call's; every transaction xe's (xe_pass=0)
#   mix   MIX "1 1 1 1 4 1": every bench kind, so xe and generic
#         transactions take turns inside blocks and every handoff runs
#         (xe_pass > 0)
# For each: TL_XE=2 (the shadow mode: each admitted transaction planned by
# xe, run by exec_tx, compared field by field) must finish with xe_sh_ok >
# 0; the TL_XE=1 run must build every block (all_built=1, left=0) with
# xe_tx > 0; bench.sh XE=1 CHECK=1 must import the xe chain with a validator
# built with HD_FT=0 (the generic handler alone, as tests/node/ft does),
# executing every block and checking its state root ("RESULT check
# all_ok=1"); and the canary (TL_XE_CANARY=1: one balance xe writes is one
# higher) must make the chains differ, so the comparison can fail.
# usage: tests/node/xe_m1/run.sh <tlc>   (from the repository root; tlc a
#        stdin build0 like seed/tlc, used as TL0C when TL0C is unset)
# Env: ACCOUNTS (default 2000), W (a work dir to keep; default temporary).
set -eu
TLC=$1
TL0C=${TL0C:-$TLC}
export TL0C
if [ -n "${W:-}" ]; then mkdir -p "$W"; else W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; fi
SRC=$(cat src-tl/drivers/node_build*.tl src-tl/drivers/node_keys.tl src-tl/drivers/node_load.tl src-tl/node/*.tl src-tl/exec/*.tl src-tl/store/*.tl src-tl/xe/*.tl src-tl/xe/xe.files | sha256sum | cut -c1-12)
B=$W/bin-$SRC; mkdir -p "$B"
[ -x "$B/val" ] || HD_FT=0 sh scripts/node-devnet/build-validator.sh "$TL0C" "$B/val" > /dev/null
fail=0
f() { echo "xe_m1: $*"; fail=1; }
kv() { echo "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
for inp in txg exp mix; do
  case $inp in txg) mix="0 0 0 0 1"; txg=1 ;; exp) mix="0 0 0 0 1"; txg=0 ;; mix) mix="1 1 1 1 4 1"; txg=0 ;; esac
  out=$(W=$W ACCOUNTS=${ACCOUNTS:-2000} PER=4 FEED=1500 VALID=25 MIX="$mix" TXG=$txg XE=1 CHECK=1 TLC=tests/crypto/tlc.sh sh scripts/node-build/bench.sh 2>&1) || { f "$inp: bench failed: $(echo "$out" | tail -3)"; continue; }
  echo "$out" | grep '^RESULT check' | sed "s/^/xe_m1: $inp: /"
  echo "$out" | grep -q '^RESULT check all_ok=1' || f "$inp: the validator did not import the xe chain"
  nb=$B/nb-xe; in=$(ls -t "$W"/in-* | head -1)
  r=$(TL_XE=1 "$nb" 500 1500 0 0 0 0 0 1 0 < "$in" 2> /dev/null | grep '^RESULT') || { f "$inp: TL_XE=1 builder failed"; continue; }
  [ "$(kv all_built "$r")" = 1 ] && [ "$(kv left "$r")" = 0 ] || f "$inp: not every block built: $r"
  xt=$(kv xe_tx "$r"); xp=$(kv xe_pass "$r")
  echo "xe_m1: $inp: xe_tx=$xt xe_pass=$xp xe_runs=$(kv xe_runs "$r")"
  [ -n "$xt" ] && [ "$xt" -gt 0 ] || f "$inp: xe ran no transaction"
  case $inp in
    mix) [ -n "$xp" ] && [ "$xp" -gt 0 ] || f "$inp: no handoff (xe_pass=$xp)" ;;
    *) [ "$xp" = 0 ] || f "$inp: xe passed $xp transactions" ;;
  esac
  s=$(TL_XE=2 "$nb" 500 1500 0 0 0 0 0 1 0 < "$in" 2>&1) || f "$inp: shadow: $(echo "$s" | grep 'xe shadow' | head -1)"
  so=$(kv xe_sh_ok "$(echo "$s" | grep '^RESULT')")
  [ -n "$so" ] && [ "$so" -gt 0 ] || f "$inp: shadow compared nothing"
  "$nb" 500 1500 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/a.chain" || f "$inp: chain run failed"
  TL_XE=1 "$nb" 500 1500 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/b.chain" || f "$inp: TL_XE=1 chain run failed"
  TL_XE=1 TL_XE_CANARY=1 "$nb" 500 1500 0 0 1 0 0 1 0 < "$in" 2> /dev/null | grep '^[ASBR] ' > "$W/c.chain" || f "$inp: canary chain run failed"
  [ -s "$W/a.chain" ] || f "$inp: empty chain"
  if cmp -s "$W/a.chain" "$W/b.chain"; then echo "xe_m1: $inp: chains identical ($(grep -c '^B ' "$W/a.chain") blocks)"; else f "$inp: the TL_XE=1 chain differs"; fi
  cmp -s "$W/a.chain" "$W/c.chain" && f "$inp: the canary did not change the chain"
done
[ $fail = 0 ] && echo "xe_m1: ok" || { echo "xe_m1: FAILED"; exit 1; }

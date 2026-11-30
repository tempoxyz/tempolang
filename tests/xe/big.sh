#!/bin/bash
# Blocks of 30,000+ transactions through xe's intake, read over the RPC and
# compared with the full node's: a lone STATE_FILES=xe validator taking
# eth_sendRawTransaction over HTTP (TL_XE_SRC=1: tests/xe/in.sh's path) on
# tests/node/pipe_devnet's one-validator genesis, nothing fed from the node
# input (NOFEED=1), a long cadence (VAL_T) so one block takes a burst of
# N_BIG transfers sent at once, a build deadline (VAL_K) whose cap on a
# block's transactions (the deadline over their measured cost, xe's
# selection) lets one block take them, and a genesis gas limit (GAS_LIMIT)
# that holds them (500M, the genesis file's, holds about 9,000 of these at
# ~55,000 gas each; the builder stops a block at PR_MAXTX, 32,768). Checks:
#  - tests/xe/big_send.sh (LONE_HOOK): every transfer admitted and
#    included, every block 0..head read over the RPC (none null), the
#    biggest one has at least MIN_BIG (30,000) transactions, its body and
#    receipts read whole and consistent (hashes, indexes, block hash and
#    number, cumulative gas to the block's gasUsed), and the validator alive
#    after those reads;
#  - in two arms (TL_XE unset, and TL_XE=3 TL_FULL_R3=1: the kernel that
#    trusts the admitted records), pipe_devnet steps 1 and 2: the chain read over its RPC against its F
#    lines, REF (STATE_FILES=full) replaying its block store with every
#    root checked and the same chain over both RPCs;
#  - tests/xe/big_ref.sh (STORE_HOOK): REF's eth_getBlockByNumber (with
#    transactions) and eth_getBlockReceipts for the biggest block are the
#    same JSON as the xe validator's (key order normalized).
# usage: bash tests/xe/big.sh   env: VAL (an xe validator ELF), REF (a
#        STATE_FILES=full one; both built when unset), N_BIG (34000),
#        MIN_BIG (30000), VAL_T (6000 ms), VAL_K (3000 ms), GAS_LIMIT
#        (4000000000), W (work dir, kept with KEEP=1 or on failure)
set -euo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$R"
W=${W:-$(mktemp -d "${TMPDIR:-/tmp}/xe_big.XXXXXX")}
mkdir -p "$W"
N_BIG=${N_BIG:-34000}; MIN_BIG=${MIN_BIG:-30000}; VAL_T=${VAL_T:-6000}; VAL_K=${VAL_K:-3000}; GAS_LIMIT=${GAS_LIMIT:-4000000000}
export N_BIG MIN_BIG
t0=$(date +%s)
# the xe validator links store/state_r3.tl (FULL_R3=1), so run3's
# TL_FULL_R3=1 runs r3's roots (an xe build otherwise links its stub)
build() { # build <state> <out>
  STATE_FILES=$1 FULL_R3=1 sh scripts/node-devnet/build-validator.sh seed/tlc "$2" > "$2.log" 2>&1 || { tail -n 5 "$2.log"; echo "xe_big: FAIL build $1"; exit 1; }
}
[ -n "${VAL:-}" ] || { VAL=$W/val_xe; build xe "$VAL"; }
[ -n "${REF:-}" ] || { REF=$W/val_full; build full "$REF"; }
fail=0
# two arms: today's execution of xe's blocks, and TL_XE=3's kernel (the
# scoreboard mode, which trusts the admitted records' gas and columns) with
# r3's roots (TL_FULL_R3=1); REF replays each chain with every root checked
# and big_ref.sh compares REF's RPC answers with the xe validator's in both
for arm in "run:TL_XE_SRC=1" "run3:TL_XE_SRC=1 TL_XE=3 TL_FULL_R3=1"; do
  a=${arm%%:*}; e=${arm#*:}
  KEEP=1 W=$W/$a VAL=$VAL REF=$REF VAL_STATE=full VAL_ENV="$e" STEPS="1 2" NOFEED=1 VAL_T=$VAL_T VAL_K=$VAL_K GAS_LIMIT=$GAS_LIMIT \
    LONE_HOOK=tests/xe/big_send.sh STORE_HOOK=tests/xe/big_ref.sh bash tests/node/pipe_devnet/run.sh > "$W/$a.log" 2>&1 || :
  grep -E '^(ok  |FAIL|big_send: |big_ref: )' "$W/$a.log" | sed "s/^/xe_big: $a: /"
  grep -q '^pipe_devnet: ok' "$W/$a.log" || { echo "xe_big: FAIL $a ($e)"; fail=1; }
  # each hook ran to its end (a hook that died early prints no ok line)
  grep -q '^big_send: ok   the validator alive' "$W/$a.log" || { echo "xe_big: FAIL $a: big_send.sh did not finish"; fail=1; }
  [ "$(grep -c '^big_ref: ok' "$W/$a.log" || :)" = 2 ] || { echo "xe_big: FAIL $a: big_ref.sh: REF's answers not compared"; fail=1; }
  grep -q 'REF imported its rpc chain.*all_ok\|REF replayed its block store.*every root checked' "$W/$a.log" || { echo "xe_big: FAIL $a: REF did not check its chain's roots"; fail=1; }
done
n=$(sed -n 's/^big_send: ok   the biggest block, [0-9]*, holds \([0-9]*\) .*/\1/p' "$W/run.log")
echo "xe_big: $(( $(date +%s) - t0 )) s"
if [ $fail = 0 ]; then echo "xe_big: ok (a block of $n transactions)"; [ -n "${KEEP:-}" ] || rm -rf "$W"
else echo "xe_big: FAIL (work dir $W)"; fi
exit $fail

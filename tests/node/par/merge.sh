#!/bin/sh
# The merge commit for parallel builds (TL_PAR_MERGE=1, node/handler_pm.tl,
# docs/engine/par_build.md) against the serial build of the same input.
# usage: tests/node/par/merge.sh   (from the repository root)
#  1. bench.sh signs a small tip20 input (0x76 TIP-20 transfers on expiring
#     nonces, txgen's tip20 preset) and builds the offline builder bench.
#  2. The bench builds it serially, with TL_PAR=2 and 3, and with TL_PAR=2
#     and 3 TL_PAR_MERGE=1, printing the chain (nb's chain mode): every
#     printed chain (genesis, blocks, receipts) byte-identical to the serial
#     one, and the merged runs merged every block (pm_blocks > 0, pm_fall=0).
#  3. TL_PAR_CANARY=5 (every worker's ring pointer guess one too high) with
#     TL_PAR_MERGE=1: every block refused by the workers' ring checks
#     (pm_blocks=0, pm_fall > 0) and the per-record commit still gives the
#     serial chain.
# env: W (work dir, default ~/.cache/tl-par-merge), ACCOUNTS (default 2000),
#      PER (default 2), FEED (default 1000), CHECK=1 also imports the merged
#      chain with the full validator (bench.sh CHECK=1, PAR=2).
set -eu
W=${W:-$HOME/.cache/tl-par-merge}
ACCOUNTS=${ACCOUNTS:-2000}; PER=${PER:-2}; FEED=${FEED:-1000}
mkdir -p "$W"
W=$W ACCOUNTS=$ACCOUNTS PER=$PER MIX="0 0 0 0 1" VALID=25 FEED=$FEED sh scripts/node-build/bench.sh > "$W/bench.out"
B=$(ls -td "$W"/bin-* | head -1)
IN=$(ls -t "$W"/in-* | head -1)
fail=0
chain() { # chain <tag> <env...>: the printed chain's digest into $W/<tag>.sum
  t=$1; shift
  env "$@" "$B/nb" 500 "$FEED" 0 0 1 0 0 1 0 < "$IN" > "$W/$t.out" 2> "$W/$t.err" || { echo "merge: $t failed: $(tail -1 "$W/$t.err")"; fail=1; }
  grep '^[ASBR] ' "$W/$t.out" | sha256sum | cut -c1-16 > "$W/$t.sum"
}
num() { grep '^RESULT' "$W/$1.out" | tr ' ' '\n' | grep "^$2=" | cut -d= -f2; }
chain s TL_PAR=0
for p in 2 3; do
  chain p$p TL_PAR=$p
  chain m$p TL_PAR=$p TL_PAR_MERGE=1
  cmp -s "$W/s.sum" "$W/p$p.sum" || { echo "merge: TL_PAR=$p chain differs"; fail=1; }
  cmp -s "$W/s.sum" "$W/m$p.sum" || { echo "merge: TL_PAR=$p TL_PAR_MERGE=1 chain differs"; fail=1; }
  b=$(num m$p pm_blocks); f=$(num m$p pm_fall)
  [ "${b:-0}" -gt 0 ] && [ "${f:-1}" = 0 ] || { echo "merge: TL_PAR=$p merged $b blocks, $f refused (why $(num m$p pm_why))"; fail=1; }
done
# the same on TL_WARM_BUILD's persistent workers, whose merged builds keep
# exec's cache across a worker's transactions and run the fast lanes
# (exec/tempo.tl px_warm)
for p in 2 3; do
  chain w$p TL_PAR=$p TL_WARM_BUILD=1 TL_PAR_MERGE=1
  cmp -s "$W/s.sum" "$W/w$p.sum" || { echo "merge: TL_PAR=$p TL_WARM_BUILD=1 TL_PAR_MERGE=1 chain differs"; fail=1; }
  b=$(num w$p pm_blocks); f=$(num w$p pm_fall)
  [ "${b:-0}" -gt 0 ] && [ "${f:-1}" = 0 ] || { echo "merge: warm TL_PAR=$p merged $b blocks, $f refused (why $(num w$p pm_why))"; fail=1; }
done
chain wc TL_PAR=2 TL_WARM_BUILD=1 TL_PAR_MERGE=1 TL_PAR_CANARY=5
cmp -s "$W/s.sum" "$W/wc.sum" || { echo "merge: warm canary chain differs"; fail=1; }
b=$(num wc pm_blocks); f=$(num wc pm_fall)
[ "${b:-1}" = 0 ] && [ "${f:-0}" -gt 0 ] || { echo "merge: warm canary merged $b blocks ($f refused): the ring checks did not refuse"; fail=1; }
chain c TL_PAR=2 TL_PAR_MERGE=1 TL_PAR_CANARY=5
cmp -s "$W/s.sum" "$W/c.sum" || { echo "merge: canary chain differs"; fail=1; }
b=$(num c pm_blocks); f=$(num c pm_fall)
[ "${b:-1}" = 0 ] && [ "${f:-0}" -gt 0 ] || { echo "merge: canary merged $b blocks ($f refused): the ring checks did not refuse"; fail=1; }
if [ "${CHECK:-0}" = 1 ]; then
  TL_PAR_MERGE=1 W=$W ACCOUNTS=$ACCOUNTS PER=$PER MIX="0 0 0 0 1" VALID=25 FEED=$FEED PAR=2 CHECK=1 sh scripts/node-build/bench.sh > "$W/check.out"
  grep -q 'RESULT check all_ok=1' "$W/check.out" || { echo "merge: CHECK import failed: $(grep RESULT "$W/check.out" | tail -1)"; fail=1; }
fi
[ $fail = 0 ] || exit 1
echo "merge: ok blocks=$(grep -c '^B ' "$W/s.out") chain=$(cat "$W/s.sum") merged=$(num m2 pm_blocks)/$(num m3 pm_blocks) warm=$(num w2 pm_blocks)/$(num w3 pm_blocks)"

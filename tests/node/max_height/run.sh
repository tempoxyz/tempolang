#!/bin/sh
# The last height (node/iface.tl if_bh_put, exec/node_adapter.tl
# na_committee): a block numbered u64::MAX runs as tempo runs it, its
# BLOCKHASH ring entry skipped (no later block can ask for it) and its T8+
# committee boundary taken from block_number.saturating_add(1)
# (crates/evm/src/block.rs apply_current_committee_system_call), instead of
# halting on the overflow of number + 1. The import driver gets an empty T12
# block at that height, with no parent (a peer's block that high fails the
# parent link before it runs, so only a parentless first block reaches
# execution), and must execute it (executed=1; the synthetic header's gas
# and roots are made up, so the block is still refused after).
# usage: tests/node/max_height/run.sh <tlc>   (from the repository root)
set -eu
TLC=$1
S=src-tl
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. "$S/node/sources.sh" > /dev/null
HEAD="$S/rt.tl $S/lib/os.tl $S/node/hex.tl"
CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
V="$S/node/vectors.tl"
SIG="$S/node/sighash.tl $S/node/authhash.tl"
"$TLC" build0 $HEAD $CRYPTO $CODEC $V $SIG $S/node/iface.tl $HOOKS $TRIE $S/node/import.tl $S/drivers/node_import.tl -o "$OUT/import" > /dev/null
python3 -I tests/node/aa_decode/gen.py --block 18446744073709551615 1791468000 tests/node/vectors/moderato_t7.txt.gz > "$OUT/max.txt"
python3 -I tests/node/aa_decode/gen.py --block 18446744073709551614 1791468000 tests/node/vectors/moderato_t7.txt.gz > "$OUT/max1.txt"
fail=0
for c in max max1; do
  st=0; "$OUT/import" < "$OUT/$c.txt" > "$OUT/log" 2>&1 || st=$?
  ex=$(sed -n 's/^blocks=1 .* executed=\([0-9]*\) .*/\1/p' "$OUT/log")
  if [ $st = 0 ] && [ "$ex" = 1 ]; then echo "ok $c"; else echo "FAIL $c: exit $st executed=${ex:-none}"; fail=1; fi
done
echo "max_height cases=2 fail=$fail"
[ $fail = 0 ]

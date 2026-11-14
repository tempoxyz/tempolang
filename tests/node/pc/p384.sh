#!/bin/sh
# Builds the P-384 / SHA-384 test driver and runs it on p384_vectors.txt,
# then the differential test of the 64-bit engine against the 32-bit
# reference (drivers/p384_ref32.tl: vectors, their mutations, crafted
# signatures, the cache), with the generated field kernels (after checking
# them against the tl0 bodies) and without them (diff0); exits nonzero on
# any mismatch. Then times one verify without the cache: bench (a repeated
# key, through its split table) and bench1 (a key's first verification).
# usage: tests/node/pc/p384.sh [tlc]   (from the repository root)
set -eu
TLC=${1:-${TLC:-$PWD/tests/crypto/tlc.sh}}
S=src-tl
O=${TMPDIR:-/tmp}/p384t.$$
trap 'rm -f "$O"' EXIT
"$TLC" build0 $S/rt.tl $S/node/pc_p384.tl $S/node/pc_p384_jit.tl $S/drivers/p384_ref32.tl $S/drivers/node_pc_p384.tl -o "$O"
"$O" < tests/node/pc/p384_vectors.txt
"$O" diff < tests/node/pc/p384_vectors.txt
"$O" diff0 < tests/node/pc/p384_vectors.txt
N=${P384_BENCH:-50}
for m in bench bench1; do
  t0=$(date +%s%N)
  "$O" $m "$N" < tests/node/pc/p384_vectors.txt > /dev/null
  t1=$(date +%s%N)
  echo "p384 $m verifies=$N us_per_verify=$(( (t1 - t0) / 1000 / N ))"
done

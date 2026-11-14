#!/bin/sh
# BLS12-381 (no Python): builds the tl0 test driver and runs the RFC 9380
# appendix J.9.1 / K.1 vectors (rfc9380_g1.txt), the frozen py_ecc vectors
# of every stage (frozen/<stage>.txt: Fp, tower, curve and codec, pairing,
# hash_to_G1, MinSig, Fr, threshold) and the frozen commonware MinSig
# vectors (frozen/commonware_minsig.txt), then the throughput bench
# (bench.sh). Usage: tests/crypto/bls/run.sh [TLC] [nobench]
#
# commonware_minsig.txt: commonware-cryptography 2026.10.0 MinSig vectors
# (the version tempo's Cargo.lock pins), produced by tests/crypto/shim
# ("shim bls 1"; "shim blscheck FILE" re-derives them byte for byte):
# sign/verify of raw messages and of union_unique(namespace, msg) with empty
# and non-empty namespaces, wrong-message / wrong-namespace / corrupted-
# signature rejects, commonware threshold dealing, partial signatures and
# recovery checked under the group key; every point in commonware's
# compressed encoding.
#
# subgroup.txt: points on the curves inside and outside G1 / G2 (generic,
# cofactor-only, small-order and subgroup-plus-small-order points); the
# driver checks each verdict of g1_in_subgroup / g2_in_subgroup, also on a
# projective copy with Z != 1, and against r P == O.
# ctmul.txt: ct_g1_mul / ct_g2_mul on edge and random scalars, frozen from
# the double-and-add-always ladder the windowed GLV / GLS code replaced, and
# both against that ladder on random inputs.
set -e
cd "$(dirname "$0")/../../.."
TLC=${1:-$(pwd)/tests/crypto/tlc.sh}
NOBENCH=${2:-}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
S=src-tl/crypto
$TLC build0 src-tl/rt.tl $S/sha256.tl $S/bls12381_consts.tl $S/bls12381_h2c_consts.tl \
  $S/bls12381_fp.tl $S/bls12381_fpmul.tl $S/jit_map.tl $S/bls12381_jit.tl $S/bls12381_tower.tl $S/bls12381_curve.tl $S/bls12381_codec.tl \
  $S/bls12381_pairing.tl $S/bls12381_h2c.tl $S/bls12381_fr.tl $S/drivers/bls_test.tl \
  -o "$OUT/bls_test" >/dev/null
total=0
for f in tests/crypto/bls/rfc9380_g1.txt tests/crypto/bls/frozen/fp.txt tests/crypto/bls/frozen/tower.txt \
    tests/crypto/bls/frozen/curve.txt tests/crypto/bls/frozen/pairing.txt tests/crypto/bls/frozen/h2c.txt \
    tests/crypto/bls/frozen/minsig.txt tests/crypto/bls/frozen/fr.txt tests/crypto/bls/frozen/threshold.txt \
    tests/crypto/bls/frozen/commonware_minsig.txt tests/crypto/bls/frozen/subgroup.txt \
    tests/crypto/bls/frozen/jitdiff.txt tests/crypto/bls/frozen/ctmul.txt; do
  n=$(grep -cv '^#' "$f")
  printf '%s vectors=%s ' "$(basename "$f" .txt)" "$n"
  "$OUT/bls_test" < "$f" > "$OUT/r.txt" || { cat "$OUT/r.txt"; echo "bls: driver failed on $f"; exit 1; }
  tail -1 "$OUT/r.txt"
  total=$((total + n))
done
echo "bls vectors=$total pass $total fail 0"
[ "$NOBENCH" = nobench ] || sh tests/crypto/bls/bench.sh "$TLC" quick

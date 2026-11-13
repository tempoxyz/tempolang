#!/bin/sh
# Build the BLS12-381 tl0 test driver and run every stage's vectors: the
# RFC 9380 appendix J.9.1 / K.1 vectors (rfc9380_g1.txt, extracted by
# extract_rfc9380.py) and py_ecc-generated vectors per stage, then the
# throughput benches. Usage: tests/crypto/bls/run.sh [TLC] [scale] [nobench]
set -e
cd "$(dirname "$0")/../../.."
TLC=${1:-$(pwd)/tests/crypto/tlc.sh}
N=${2:-1}
NOBENCH=${3:-}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
S=src-tl/crypto
python3 tests/crypto/bls/gen_consts.py
python3 tests/crypto/bls/gen_curve.py
python3 tests/crypto/bls/gen_h2c.py
python3 tests/crypto/bls/gen_fpmul.py
$TLC build0 src-tl/rt.tl $S/sha256.tl $S/bls12381_consts.tl $S/bls12381_h2c_consts.tl \
  $S/bls12381_fp.tl $S/bls12381_fpmul.tl $S/bls12381_tower.tl $S/bls12381_curve.tl $S/bls12381_codec.tl \
  $S/bls12381_pairing.tl $S/bls12381_h2c.tl $S/bls12381_fr.tl $S/drivers/bls_test.tl \
  -o "$OUT/bls_test" >/dev/null
cp tests/crypto/bls/rfc9380_g1.txt "$OUT/v_rfc9380.txt"
for st in "rfc9380 0" "fp $((200 * N))" "tower $((20 * N))" "curve $((12 * N))" "pairing $((3 * N))" \
    "h2c $((8 * N))" "minsig $((3 * N))" "fr $((40 * N))" "threshold $((4 * N))"; do
  set -- $st
  [ "$1" = rfc9380 ] || python3 tests/crypto/bls/vectors.py $1 $2 11 > "$OUT/v_$1.txt"
  printf '%s vectors=%s ' "$1" "$(wc -l < "$OUT/v_$1.txt")"
  "$OUT/bls_test" < "$OUT/v_$1.txt" > "$OUT/r_$1.txt" || { cat "$OUT/r_$1.txt"; echo "bls: driver failed on $1"; exit 1; }
  tail -1 "$OUT/r_$1.txt"
done
# Frozen commonware-cryptography 2026.10.0 MinSig vectors (the version
# tempo's Cargo.lock pins), produced by tests/crypto/shim ("shim bls 1";
# "shim blscheck FILE" re-derives them byte for byte): sign/verify of raw
# messages and of union_unique(namespace, msg) with empty and non-empty
# namespaces, wrong-message / wrong-namespace / corrupted-signature rejects,
# commonware threshold dealing, partial signatures and recovery checked
# under the group key; every point in commonware's compressed encoding.
grep -v '^#' tests/crypto/bls/frozen/commonware_minsig.txt > "$OUT/v_commonware.txt"
printf 'commonware vectors=%s ' "$(wc -l < "$OUT/v_commonware.txt")"
"$OUT/bls_test" < "$OUT/v_commonware.txt" > "$OUT/r_commonware.txt" || { cat "$OUT/r_commonware.txt"; echo "bls: driver failed on commonware"; exit 1; }
tail -1 "$OUT/r_commonware.txt"
[ "$NOBENCH" = nobench ] || python3 tests/crypto/bls/bench.py "$OUT/bls_test"


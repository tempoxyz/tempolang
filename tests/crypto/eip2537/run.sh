#!/bin/sh
# EIP-2537 precompiles and hash_to_G2: builds the driver and runs the
# official EIP-2537 vectors (ethereum/EIPs assets/eip-2537/*.json), go-
# ethereum's core/vm/testdata/precompiles/bls*.json (geth-*.json) and the
# RFC 9380 J.10.1 vectors (rfc9380_g2.txt).
# Usage: tests/crypto/eip2537/run.sh [TLC]
set -e
cd "$(dirname "$0")/../../.."
TLC=${1:-$(pwd)/tests/crypto/tlc.sh}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
S=src-tl/crypto
python3 tests/crypto/eip2537/gen.py consts > "$OUT/consts.tl"
cmp -s "$OUT/consts.tl" $S/bls12381_h2c_g2_consts.tl || { echo "eip2537: bls12381_h2c_g2_consts.tl is stale"; exit 1; }
$TLC build0 src-tl/rt.tl $S/sha256.tl $S/bls12381_consts.tl $S/bls12381_h2c_consts.tl \
  $S/bls12381_fp.tl $S/bls12381_fpmul.tl $S/bls12381_tower.tl $S/bls12381_curve.tl $S/bls12381_codec.tl \
  $S/bls12381_pairing.tl $S/bls12381_h2c.tl $S/bls12381_fr.tl $S/bls12381_h2c_g2_consts.tl \
  $S/bls12381_h2c_g2.tl $S/bls12381_eip2537.tl $S/drivers/eip2537.tl -o "$OUT/eip2537" >/dev/null
python3 tests/crypto/eip2537/gen.py bin "$OUT"
pass=0
fail=0
for c in "$OUT"/chunk_*.bin; do
  id=$(basename "$c" .bin | sed 's/chunk_//')
  r=$("$OUT/eip2537" < "$c") || true
  echo "$r" | grep '^fail ' | while read -r _ rec op err; do
    name=$(grep "^$id " "$OUT/names.txt" | sed -n "$((rec + 1))p")
    echo "eip2537: FAIL op=$op err=$err $name"
  done
  p=$(echo "$r" | sed -n 's/^pass \([0-9]*\) fail \([0-9]*\)$/\1/p')
  f=$(echo "$r" | sed -n 's/^pass \([0-9]*\) fail \([0-9]*\)$/\2/p')
  [ -n "$p" ] || { echo "eip2537: driver crashed on chunk $id"; p=0; f=$(grep -c "^$id " "$OUT/names.txt"); }
  pass=$((pass + p))
  fail=$((fail + f))
done
echo "eip2537 vectors=$((pass + fail)) pass $pass fail $fail"
[ "$fail" = 0 ]


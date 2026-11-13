#!/bin/sh
# BN254 (alt_bn128) precompile vectors for src-tl/crypto/bn254_precompile.tl
# over crypto/bn254.tl: go-ethereum's bn256{Add,ScalarMul,Pairing}.json plus
# hand-built invalid inputs (published.txt) and random add / mul / pairing
# vectors from py_ecc (vectors.py). usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-40}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/bn254.tl crypto/bn254_precompile.tl crypto/drivers/bn254.tl -o "$out/bn" >/dev/null
python3 "$here/vectors.py" "$out/random.txt" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
fail=0
for f in "$here/published.txt" "$out/random.txt"; do
  r=$("$out/bn" < "$f") || { printf '%s\n' "$r" | head -5; echo "bn254: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

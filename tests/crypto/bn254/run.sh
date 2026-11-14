#!/bin/sh
# BN254 (alt_bn128) precompile vectors for src-tl/crypto/bn254_precompile.tl
# over crypto/bn254.tl: go-ethereum's bn256{Add,ScalarMul,Pairing}.json plus
# hand-built invalid inputs (published.txt) and frozen random add / mul /
# pairing vectors checked by py_ecc (frozen/random.txt), each on
# crypto/bn254_jit.tl's generated code and on crypto/bn254.tl, then the
# differential of diff.txt (random and edge inputs on both engines).
# usage: tests/crypto/bn254/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/bn254.tl crypto/jit_map.tl crypto/bn254_jit.tl crypto/bn254_precompile.tl crypto/drivers/bn254.tl -o "$out/bn" >/dev/null
fail=0
for f in "$here/published.txt" "$here/frozen/random.txt" "$here/diff.txt"; do
  r=$(vec "$f" | "$out/bn") || { printf '%s\n' "$r" | head -5; echo "bn254: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

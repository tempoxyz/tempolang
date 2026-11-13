#!/bin/sh
# BLAKE3 vectors for src-tl/crypto/blake3.tl: the official test_vectors.json
# (official.txt: every input length, hash / keyed_hash / derive_key, extended
# output) and frozen random inputs, keys, contexts and output lengths checked
# by the 'blake3' package (frozen/random.txt.gz).
# usage: tests/crypto/blake3/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/blake3.tl crypto/drivers/blake3.tl -o "$out/b3" >/dev/null
fail=0
for f in "$here/official.txt" "$here/frozen/random.txt.gz"; do
  r=$(vec "$f" | "$out/b3") || { printf '%s\n' "$r" | head -5; echo "blake3: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

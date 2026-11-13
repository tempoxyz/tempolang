#!/bin/sh
# BLAKE3 vectors for src-tl/crypto/blake3.tl: the official test_vectors.json
# (every input length, hash / keyed_hash / derive_key, extended output) and
# random inputs, keys, contexts and output lengths from the 'blake3'
# package. usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-200}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/blake3.tl crypto/drivers/blake3.tl -o "$out/b3" >/dev/null
python3 "$here/vectors.py" random "$out/random.txt" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
# the driver reads at most 1 MiB of stdin: random vectors go in pieces
split -l 40 "$out/random.txt" "$out/random."
fail=0
for f in "$here/official.txt" "$out"/random.??; do
  r=$("$out/b3" < "$f") || { printf '%s\n' "$r" | head -5; echo "blake3: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

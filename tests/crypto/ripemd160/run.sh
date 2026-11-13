#!/bin/sh
# RIPEMD-160 vectors for src-tl/crypto/ripemd160.tl: the RIPEMD-160 page's
# test vectors (incl. a million 'a'), as digests and as 0x03 precompile
# words, and random messages from hashlib (cross-checked with
# pycryptodome). usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-300}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/ripemd160.tl crypto/drivers/ripemd160.tl -o "$out/d" >/dev/null
python3 "$here/vectors.py" "$out/random.txt" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
files="$here/published.txt $out/random.txt"
fail=0
for f in $files; do
  r=$("$out/d" < "$f") || { printf '%s\n' "$r" | head -5; echo "ripemd160: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

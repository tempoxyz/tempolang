#!/bin/sh
# X25519 (RFC 7748) vectors for src-tl/crypto/x25519.tl: the RFC's section
# 5.2 and 6.1 vectors (with the 1 and 1,000 step iterations; X25519_SLOW=1
# adds 1,000,000), every Wycheproof x25519 test, and random scalars, public
# keys and shared secrets from 'cryptography'. usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-100}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/x25519.tl crypto/drivers/x25519.tl -o "$out/x2" >/dev/null
python3 "$here/vectors.py" "$out/random.txt" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
files="$here/rfc7748.txt $here/wycheproof.txt $out/random.txt"
[ "${X25519_SLOW:-0}" = 1 ] && files="$files $here/iter1m.txt"
fail=0
for f in $files; do
  r=$("$out/x2" < "$f") || { printf '%s\n' "$r" | head -5; echo "x25519: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

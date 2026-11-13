#!/bin/sh
# HMAC-SHA256 / HKDF-SHA256 vectors for src-tl/crypto/hmac_sha256.tl: RFC
# 4231 (test cases 1-7), RFC 5869 (A.1-A.3) and random keys, messages and
# HKDF inputs from 'cryptography'. usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-200}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/sha256.tl crypto/hmac_sha256.tl crypto/drivers/hmac.tl -o "$out/hm" >/dev/null
python3 "$here/vectors.py" "$out/random.txt" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
fail=0
for f in "$here/published.txt" "$out/random.txt"; do
  r=$("$out/hm" < "$f") || { printf '%s\n' "$r" | head -5; echo "hmac: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

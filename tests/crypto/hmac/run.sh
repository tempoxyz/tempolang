#!/bin/sh
# HMAC-SHA256 / HKDF-SHA256 vectors for src-tl/crypto/hmac_sha256.tl: RFC
# 4231 (test cases 1-7), RFC 5869 (A.1-A.3) and frozen random keys, messages
# and HKDF inputs checked by 'cryptography' (frozen/random.txt.gz).
# usage: tests/crypto/hmac/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/sha256.tl crypto/hmac_sha256.tl crypto/drivers/hmac.tl -o "$out/hm" >/dev/null
fail=0
for f in "$here/published.txt" "$here/frozen/random.txt.gz"; do
  r=$(vec "$f" | "$out/hm") || { printf '%s\n' "$r" | head -5; echo "hmac: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

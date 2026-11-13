#!/bin/sh
# X25519 (RFC 7748) vectors for src-tl/crypto/x25519.tl: the RFC's section
# 5.2 and 6.1 vectors (with the 1 and 1,000 step iterations; X25519_SLOW=1
# adds 1,000,000), every Wycheproof x25519 test, and frozen random scalars,
# public keys and shared secrets checked by 'cryptography' (frozen/random.txt).
# usage: tests/crypto/x25519/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/x25519.tl crypto/drivers/x25519.tl -o "$out/x2" >/dev/null
files="$here/rfc7748.txt $here/wycheproof.txt $here/frozen/random.txt"
[ "${X25519_SLOW:-0}" = 1 ] && files="$files $here/iter1m.txt"
fail=0
for f in $files; do
  r=$(vec "$f" | "$out/x2") || { printf '%s\n' "$r" | head -5; echo "x25519: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

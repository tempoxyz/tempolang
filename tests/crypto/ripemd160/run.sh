#!/bin/sh
# RIPEMD-160 vectors for src-tl/crypto/ripemd160.tl: the RIPEMD-160 page's
# test vectors (incl. a million 'a'), as digests and as 0x03 precompile
# words, and frozen random messages checked by hashlib and pycryptodome
# (frozen/random.txt.gz).
# usage: tests/crypto/ripemd160/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/ripemd160.tl crypto/drivers/ripemd160.tl -o "$out/d" >/dev/null
fail=0
for f in "$here/published.txt" "$here/frozen/random.txt.gz"; do
  r=$(vec "$f" | "$out/d") || { printf '%s\n' "$r" | head -5; echo "ripemd160: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

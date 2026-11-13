#!/bin/sh
# ChaCha20-Poly1305 (RFC 8439) vectors for src-tl/crypto/chacha20poly1305.tl:
# the RFC's section 2 and appendix A vectors, Wycheproof (96-bit nonces) and
# frozen random seals, tampered opens, ChaCha20 and Poly1305 checked by
# 'cryptography' (frozen/random.txt.gz).
# usage: tests/crypto/chacha20poly1305/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/chacha20poly1305.tl crypto/drivers/chacha20poly1305.tl -o "$out/cp" >/dev/null
fail=0
for f in "$here/rfc8439.txt" "$here/wycheproof.txt" "$here/frozen/random.txt.gz"; do
  r=$(vec "$f" | "$out/cp") || { printf '%s\n' "$r" | head -5; echo "chacha20poly1305: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

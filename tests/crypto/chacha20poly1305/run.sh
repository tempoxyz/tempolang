#!/bin/sh
# ChaCha20-Poly1305 (RFC 8439) vectors for src-tl/crypto/chacha20poly1305.tl:
# the RFC's section 2 and appendix A vectors, Wycheproof (96-bit nonces) and
# random seals, tampered opens, ChaCha20 and Poly1305 from 'cryptography'.
# usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-200}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/chacha20poly1305.tl crypto/drivers/chacha20poly1305.tl -o "$out/cp" >/dev/null
python3 "$here/vectors.py" "$out/random.txt" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
# the driver reads at most 1 MiB of stdin: random vectors go in pieces
split -l 150 "$out/random.txt" "$out/random."
fail=0
for f in "$here/rfc8439.txt" "$here/wycheproof.txt" "$out"/random.??; do
  r=$("$out/cp" < "$f") || { printf '%s\n' "$r" | head -5; echo "chacha20poly1305: FAIL on $(basename "$f")"; fail=1; continue; }
  printf '%s (%s)\n' "$r" "$(basename "$f")"
done
[ $fail = 0 ] || exit 1

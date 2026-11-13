#!/bin/sh
# Ed25519 vectors for src-tl/crypto/ed25519.tl with commonware's (ed25519-
# consensus / ZIP215) verdicts: RFC 8032 7.1, every Wycheproof
# ed25519_test.json case, the 'Taming the many EdDSAs' speccheck cases, edge
# encodings, random sign/verify checked by 'cryptography', and commonware's
# namespaced union_unique payload, frozen from a reference verifier that
# implements the rules (frozen/).
# usage: tests/crypto/ed25519/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/sha512.tl crypto/ed25519.tl crypto/drivers/ed25519.tl -o "$out/ed25519" >/dev/null
vec "$here/frozen/in.txt.gz" > "$out/in.txt"
"$out/ed25519" < "$out/in.txt" > "$out/got.txt" || { tail -1 "$out/got.txt"; echo "ed25519: driver failed (self-check)"; exit 1; }
if ! cmp -s "$out/got.txt" "$here/frozen/expected.txt"; then
  paste -d'|' "$out/in.txt" "$out/got.txt" "$here/frozen/expected.txt" | awk -F'|' '$2 != $3 {print "case:", substr($1, 1, 80), "got:", $2, "want:", $3; if (++k == 5) exit}'
  echo "ed25519: FAIL"
  exit 1
fi
echo "ed25519: $(wc -l < "$here/frozen/expected.txt") cases pass (sign, verify, commonware ZIP215 verdicts)"

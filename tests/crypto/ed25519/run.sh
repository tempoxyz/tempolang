#!/bin/sh
# Ed25519 vectors for src-tl/crypto/ed25519.tl with commonware's (ed25519-
# consensus / ZIP215) verdicts: RFC 8032 7.1, Wycheproof ed25519_test.json,
# the 'Taming the many EdDSAs' speccheck cases, edge encodings, random
# sign/verify against 'cryptography', and commonware's namespaced
# union_unique payload. Python is only the generator (vectors.py, whose
# reference verifier implements the rules). usage: run.sh [TLC] [NRANDOM]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
nr=${2:-64}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/sha512.tl crypto/ed25519.tl crypto/drivers/ed25519.tl -o "$out/ed25519" >/dev/null
n=$(python3 "$here/vectors.py" "$out" "$nr" 1 2>"$out/gen.err") || { cat "$out/gen.err"; echo "ed25519: generator failed"; exit 1; }
m=$(python3 "$here/ns_vectors.py" "$out" 16 1)
n=$((n + m))
"$out/ed25519" < "$out/in.txt" > "$out/got.txt" || { tail -1 "$out/got.txt"; echo "ed25519: driver failed (self-check)"; exit 1; }
if ! cmp -s "$out/got.txt" "$out/expected.txt"; then
  paste -d'|' "$out/in.txt" "$out/got.txt" "$out/expected.txt" | awk -F'|' '$2 != $3 {print "case:", substr($1, 1, 80), "got:", $2, "want:", $3; if (++k == 5) exit}'
  echo "ed25519: FAIL"
  exit 1
fi
echo "ed25519: $n cases pass (sign, verify, commonware ZIP215 verdicts)"

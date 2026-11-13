#!/bin/sh
# Node hook secp256k1_recover (Tempo sender recovery, low-s enforced).
# usage: run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl/crypto"
"$tlc" build0 ../rt.tl keccak.tl keccak_f.tl sha256.tl secp256k1.tl ecrecover.tl p256.tl webauthn.tl hooks.tl drivers/hooks.tl -o "$out/hooks" >/dev/null
n=$(python3 "$here/vectors.py" "$out")
"$out/hooks" < "$out/vectors.txt" > "$out/got.txt" || { echo "hooks: driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$out/expected.txt"; then
  diff "$out/got.txt" "$out/expected.txt" | head -5
  echo "hooks: FAIL"
  exit 1
fi
echo "hooks: secp256k1_recover $n vectors pass (valid, high-s twins rejected, bad parity, bad r)"

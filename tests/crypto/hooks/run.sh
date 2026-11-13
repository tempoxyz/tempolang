#!/bin/sh
# Node hook secp256k1_recover (Tempo sender recovery, low-s enforced) on the
# frozen vectors (frozen/, from coincurve): valid, high-s twins rejected, bad
# parity, bad r.
# usage: tests/crypto/hooks/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl/crypto"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 ../rt.tl keccak.tl keccak_f.tl sha256.tl secp256k1.tl ecrecover.tl p256.tl webauthn.tl hooks.tl drivers/hooks.tl -o "$out/hooks" >/dev/null
vec "$here/frozen/vectors.txt" | "$out/hooks" > "$out/got.txt" || { echo "hooks: driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$here/frozen/expected.txt"; then
  diff "$out/got.txt" "$here/frozen/expected.txt" | head -5
  echo "hooks: FAIL"
  exit 1
fi
echo "hooks: secp256k1_recover $(wc -l < "$here/frozen/expected.txt") vectors pass (valid, high-s twins rejected, bad parity, bad r)"

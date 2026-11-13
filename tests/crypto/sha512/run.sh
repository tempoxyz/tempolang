#!/bin/sh
# SHA-512 vectors for src-tl/crypto/sha512.tl. usage: run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/sha512.tl crypto/drivers/sha512.tl -o "$out/sha512" >/dev/null
n=$(python3 "$here/vectors.py" "$out")
"$out/sha512" < "$out/msgs.txt" > "$out/got.txt" || { echo "sha512: driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$out/expected.txt"; then
  diff "$out/got.txt" "$out/expected.txt" | head -5
  echo "sha512: FAIL"
  exit 1
fi
echo "sha512: $n vectors pass (one-shot and streamed in 1/7/64/65-byte pieces)"

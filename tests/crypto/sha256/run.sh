#!/bin/sh
# SHA-256 vectors for src-tl/crypto/sha256.tl. usage: run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/sha256.tl crypto/drivers/sha256.tl -o "$out/sha256" >/dev/null
n=$(python3 "$here/vectors.py" "$out")
"$out/sha256" < "$out/msgs.txt" > "$out/got.txt" || { echo "sha256: driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$out/expected.txt"; then
  diff "$out/got.txt" "$out/expected.txt" | head -5
  echo "sha256: FAIL"
  exit 1
fi
echo "sha256: $n vectors pass (one-shot and streamed in 1/7/64/65-byte pieces)"

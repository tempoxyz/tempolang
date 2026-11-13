#!/bin/sh
# SHA-512 vectors for src-tl/crypto/sha512.tl: FIPS 180-4 examples, every
# length 0..260, block-boundary lengths and random messages, frozen with
# hashlib as the oracle (frozen/). Throughput: tests/crypto/bench.sh.
# usage: tests/crypto/sha512/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/sha512.tl crypto/drivers/sha512.tl -o "$out/sha512" >/dev/null
vec "$here/frozen/msgs.txt.gz" | "$out/sha512" > "$out/got.txt" || { echo "sha512: driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$here/frozen/expected.txt"; then
  diff "$out/got.txt" "$here/frozen/expected.txt" | head -5
  echo "sha512: FAIL"
  exit 1
fi
echo "sha512: $(wc -l < "$here/frozen/expected.txt") vectors pass (one-shot and streamed in 1/7/64/65-byte pieces)"

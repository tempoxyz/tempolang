#!/bin/sh
# SHA-256 vectors for src-tl/crypto/sha256.tl and, when cpuid reports it,
# crypto/sha256_shani.tl's SHA-NI path: FIPS 180-4 examples, every length
# 0..199, block-boundary lengths and random messages, frozen with hashlib as
# the oracle (frozen/). Throughput: tests/crypto/bench.sh.
# usage: tests/crypto/sha256/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/sha256.tl crypto/drivers/sha256.tl -o "$out/sha256" >/dev/null
"$tlc" build0 rt.tl crypto/sha256.tl crypto/jit_map.tl crypto/x86_jit.tl crypto/sha256_shani.tl crypto/drivers/sha256_lib.tl crypto/drivers/sha256_ni.tl -o "$out/sha256ni" >/dev/null
n=$(wc -l < "$here/frozen/expected.txt")
vec "$here/frozen/msgs.txt.gz" | "$out/sha256" > "$out/got.txt" || { echo "sha256: driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$here/frozen/expected.txt"; then
  diff "$out/got.txt" "$here/frozen/expected.txt" | head -5
  echo "sha256: FAIL"
  exit 1
fi
echo "sha256: $n vectors pass (one-shot and streamed in 1/7/64/65-byte pieces)"
if [ "$("$out/sha256ni" have)" != 1 ]; then
  echo "sha-ni: skipped (no cpu support)"
  exit 0
fi
vec "$here/frozen/msgs.txt.gz" | "$out/sha256ni" > "$out/got.txt" || { echo "sha256 (sha-ni): driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$here/frozen/expected.txt"; then
  diff "$out/got.txt" "$here/frozen/expected.txt" | head -5
  echo "sha256 (sha-ni): FAIL"
  exit 1
fi
echo "sha256 (sha-ni): $n vectors pass (one-shot and streamed in 1/7/64/65-byte pieces)"

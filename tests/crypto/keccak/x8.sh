#!/bin/sh
# Keccak-256 known answers and scalar comparisons for the bulk import's x8 API.
# usage: tests/crypto/keccak/x8.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/jit_map.tl \
  crypto/x86_jit.tl crypto/keccak_jit.tl "$here/x8.tl" x86dec.tl crypto/jit_bound.tl \
  -o "$out/keccak-x8" >/dev/null
"$out/keccak-x8"

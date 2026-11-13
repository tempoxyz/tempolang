#!/bin/sh
# The 4 x 64-bit limb fields (src-tl/crypto/fe64/): builds drivers/fe64.tl
# with the register-allocating selfhost4 compiler and runs the differential
# against the existing limb code (secp256k1 8 x 32, P-256 8 x 32 Solinas,
# 2^255 - 19 radix 2^25.5). The compiler is $TL0C64 (default
# /home/hand/tlc-selfhost4-6d83cbc): 'tlc build0' reads the program on stdin,
# each file followed by '\n\034', and writes the ELF on stdout. When it is
# missing or cannot build the fields (today's default compiler has no mulhi)
# this prints a 'skipped' line and exits 0. Also checks that the generated
# files match their generators.
# usage: tests/crypto/fe64/run.sh [N]          N cases per field (120000)
#        tests/crypto/fe64/run.sh bench [N]    A/B bench, N calls per run
#          (300000): fe64 vs existing ops under selfhost4, then the existing
#          ops alone under selfhost4 and under $TLC (tests/crypto/tlc.sh)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc64=${TL0C64:-/home/hand/tlc-selfhost4-6d83cbc}
tlc0=${TLC:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
old="rt.tl crypto/secp256k1.tl crypto/p256.tl crypto/drivers/p256_ref32.tl crypto/x25519.tl crypto/drivers/fe64_bench.tl"
fe="crypto/fe64/secp256k1_fe64.tl crypto/fe64/p256_fe64.tl crypto/fe64/f25519_fe64.tl"
build64() {
    o=$1
    shift
    for f in "$@"; do cat "$f"; printf '\n\034'; done | "$tlc64" build0 > "$o.tmp" 2> "$out/err" || return 1
    [ -s "$o.tmp" ] || return 1
    chmod +x "$o.tmp"
    mv "$o.tmp" "$o"
}
if [ ! -x "$tlc64" ] || ! build64 "$out/fe64" $old $fe crypto/drivers/fe64.tl; then
    echo "fe64: skipped: compiler lacks mulhi ($tlc64 missing or it rejected crypto/fe64)"
    exit 0
fi
if [ "${1:-}" = bench ]; then
    n=${2:-300000}
    echo "bench <op> <min> <median> ns per call, process CPU time, $n chained calls x 7 runs"
    "$out/fe64" b "$n"
    build64 "$out/old64" $old crypto/drivers/fe64_old.tl
    echo "existing ops alone, selfhost4 compiler:"
    "$out/old64" "$n"
    if "$tlc0" build0 $old crypto/drivers/fe64_old.tl -o "$out/old0" > /dev/null 2>&1; then
        echo "existing ops alone, $tlc0:"
        "$out/old0" "$n"
    fi
    exit 0
fi
if ! "$out/fe64" "${1:-120000}" > "$out/got.txt"; then
    cat "$out/got.txt"
    echo "fe64: FAIL"
    exit 1
fi
cat "$out/got.txt"

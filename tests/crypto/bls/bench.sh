#!/bin/sh
# BLS12-381 / EIP-2537 throughput on process CPU time (no Python): builds
# src-tl/crypto/drivers/bls_bench.tl and runs it. Usage:
# tests/crypto/bls/bench.sh [TLC] [quick]
set -e
cd "$(dirname "$0")/../../.."
TLC=${1:-$(pwd)/tests/crypto/tlc.sh}
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
S=src-tl/crypto
$TLC build0 src-tl/rt.tl $S/sha256.tl $S/bls12381_consts.tl $S/bls12381_h2c_consts.tl \
  $S/bls12381_fp.tl $S/bls12381_fpmul.tl $S/bls12381_jit.tl $S/bls12381_tower.tl $S/bls12381_curve.tl $S/bls12381_codec.tl \
  $S/bls12381_pairing.tl $S/bls12381_h2c.tl $S/bls12381_fr.tl $S/bls12381_h2c_g2_consts.tl \
  $S/bls12381_h2c_g2.tl $S/bls12381_eip2537.tl $S/drivers/bls_bench.tl -o "$OUT/bls_bench" >/dev/null
"$OUT/bls_bench" ${2:-}

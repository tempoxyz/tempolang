#!/bin/sh
# Full finite old/generated/Python DEX parity and actual overflow SIGILL.
# The argument is RAW TL0C, never tests/crypto/tlc.sh (binary stdout).
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd -P)
cd "$root"
compiler=${1:-${TL0C:-$root/seed/tlc}}
case "$compiler" in /*) ;; *) compiler="$root/$compiler" ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/dex-price.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
python3 -B tests/node/dex_price_kernel/test_controls.py
python3 -B tests/node/dex_price_kernel/run.py --execute --compiler "$compiler" --out "$T/gate"

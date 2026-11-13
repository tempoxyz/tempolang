#!/bin/sh
# Every crypto lane check: tests/crypto/run.sh [TLC]
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
fail=0
for t in ctlint keccak sha256 x86 secp256k1 hooks p256 webauthn bls; do
  if [ -x "$here/$t/run.sh" ]; then
    "$here/$t/run.sh" "$tlc" || { echo "$t: FAIL"; fail=1; }
  fi
done
exit $fail

#!/bin/sh
# Every crypto lane check: tests/crypto/run.sh [TLC]
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
fail=0
for t in ctlint chacha20poly1305 x86 secp256k1 p256 webauthn bls eip2537 fe64; do
  if [ -x "$here/$t/run.sh" ]; then
    if [ "$t" = fe64 ]; then
      # fe64/run.sh takes a case count, and the compiler as $TLC
      TLC="$tlc" "$here/fe64/run.sh" || { echo "$t: FAIL"; fail=1; }
    else
      "$here/$t/run.sh" "$tlc" || { echo "$t: FAIL"; fail=1; }
    fi
  fi
done
"$here/clash.sh" "$tlc" || { echo "clash: FAIL"; fail=1; }
exit $fail

#!/bin/sh
# ctlint: every rule fires on bad.tl, and the crypto sources are clean.
# usage: tests/crypto/ctlint/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/ctlint.tl -o "$out/ctlint" >/dev/null
"$out/ctlint" < "$here/bad.tl" > "$out/bad.txt" && { echo "ctlint: bad.tl passed"; exit 1; }
if ! cmp -s "$out/bad.txt" "$here/bad.expected"; then
  diff "$out/bad.txt" "$here/bad.expected" || true
  echo "ctlint: FAIL (bad.tl)"
  exit 1
fi
cat crypto/*.tl | "$out/ctlint" || { echo "ctlint: FAIL (src-tl/crypto)"; exit 1; }
echo "ctlint: all 8 rules fire on bad.tl (12 violations as expected); src-tl/crypto/*.tl clean"

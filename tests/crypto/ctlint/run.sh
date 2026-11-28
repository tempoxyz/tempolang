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
cat crypto/*.tl "$here/required.tl" | "$out/ctlint" > "$out/src.txt" || { cat "$out/src.txt"; echo "ctlint: FAIL (src-tl/crypto)"; exit 1; }
sum=$(tail -n 1 "$out/src.txt")
# the machine code: ctx86 on its planted bugs and on the crypto programs
"$tlc" build0 rt.tl x86.tl elf.tl tl0c/lex.tl tl0c/scope.tl tl0c/enum.tl tl0c/parse.tl tl0c/gen.tl tl0c/safety.tl tl0c/region.tl tl0c/units.tl tl0c/session.tl tl0c/capck.tl tl0c/effects.tl tl0c/det.tl tl0c/after.tl tl0c/checked.tl tl0c/infer.tl tl0c/pure.tl tl0c/own.tl crypto/ctx86.tl -o "$out/ctx86" >/dev/null
cd "$root"
"$out/ctx86" tests/crypto/ctlint/x86bad.files > "$out/x86bad.txt" 2>&1 && { echo "ctx86: x86bad passed"; exit 1; }
cmp -s "$out/x86bad.txt" "$here/x86bad.expected" || { diff "$out/x86bad.txt" "$here/x86bad.expected"; echo "ctx86: FAIL (x86bad)"; exit 1; }
nx=0
for l in $(grep -v '^[#!]' src-tl/tests/crypto_ctx86.run); do
  "$out/ctx86" "$l" > "$out/x.txt" 2>&1 || { cat "$out/x.txt"; echo "ctx86: FAIL ($l)"; exit 1; }
  nx=$((nx + 1))
done
echo "ctx86: x86bad caught (4 planted); $nx programs' ct_ code branches only to the trap and loop exits"
cd "$root/src-tl"
# the 4 x 64-bit limb fields (built only by the selfhost4 compiler; linted always)
cat crypto/fe64/*.tl | "$out/ctlint" || { echo "ctlint: FAIL (src-tl/crypto/fe64)"; exit 1; }
echo "ctlint: all 10 rules fire on bad.tl ($(tail -n 1 "$here/bad.expected" | cut -d' ' -f2-) as expected); src-tl/crypto/*.tl with required.tl clean (${sum#ctlint: }); crypto/fe64/*.tl clean"

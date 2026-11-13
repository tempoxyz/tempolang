#!/bin/sh
# x86_crypto.tl encodings match GNU as on 1400 random instances of 14 forms.
# usage: tests/crypto/x86/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl x86.tl crypto/x86_crypto.tl crypto/drivers/x86_crypto.tl -o "$out/x" >/dev/null
"$out/x" asm > "$out/a.s"
"$out/x" hex > "$out/got.txt"
as --64 -o "$out/a.o" "$out/a.s"
objdump -d --insn-width=16 "$out/a.o" | awk -F'	' '/^ *[0-9a-f]+:	/ { gsub(/ /, "", $2); print $2 }' > "$out/want.txt"
n=$(wc -l < "$out/a.s")
if ! cmp -s "$out/got.txt" "$out/want.txt"; then
  paste -d '|' "$out/a.s" "$out/got.txt" "$out/want.txt" | awk -F'|' '$2 != $3' | head -5
  echo "x86_crypto: FAIL"
  exit 1
fi
echo "x86_crypto: $n encodings match GNU as (mulx adcx adox, AVX-512 IFMA/F zmm forms)"

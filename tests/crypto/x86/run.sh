#!/bin/sh
# x86_crypto.tl and x86_jit.tl encodings match GNU as on 7800 random
# instances of 78 forms (1400 of x86_crypto.tl's 14, 6400 of x86_jit.tl's
# 64: 20 general-register forms, 13 SHA-extension xmm/cpuid forms, 10
# forms of the AVX-512 keccak code: EVEX xmm0..31, xgetbv, jz, test, and 21
# of the 8-way and padding code: EVEX zmm, gathers, opmask loads and
# stores, k-register forms, bzhi, cmovb, ALU imm, jb/jmp/call); then
# x86_jit.tl's generated blake2b, sha256 and SHA-NI sha256 functions run
# against the tl0 references (drivers/x86_jit_rt.tl; SHA-NI only when cpuid
# reports it).
# usage: tests/crypto/x86/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl x86.tl crypto/x86_crypto.tl crypto/x86_jit.tl crypto/drivers/x86_crypto.tl -o "$out/x" >/dev/null
"$tlc" build0 rt.tl crypto/sha256.tl crypto/blake2f.tl crypto/x86_jit.tl crypto/sha256_shani.tl crypto/drivers/x86_jit_rt.tl -o "$out/rt" >/dev/null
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
echo "x86_crypto: $n encodings match GNU as (mulx adcx adox, AVX-512 IFMA/F zmm forms; x86_jit ALU/mem/shift/imm/bswap/push/pop/dec/jnz rel32 forms; SHA-NI sha256rnds2/msg1/msg2, pshufb pshufd palignr pblendw paddd punpckhqdq movdqa movdqu, cpuid; EVEX xmm vpxorq vpternlogq vprolq vmovdqa64 vmovq, xgetbv, jz rel32, test; EVEX zmm vpxorq vpternlogq vprolq vmovdqa64 vmovdqu64 vmovdqu8 vpgatherqq, kxnorw kmovw kmovq vzeroupper, bzhi cmovb or/sub/cmp imm, jb jmp call rel32, sub)"
"$out/rt"
"$out/rt" z | grep -q '^sha-ni: skipped (no cpu support)$' || { echo "x86_jit: forced no-SHA-NI path failed"; exit 1; }


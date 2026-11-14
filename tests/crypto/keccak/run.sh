#!/bin/sh
# Keccak-256 / SHA3-256 vectors for src-tl/crypto/keccak.tl: the published
# Keccak/NIST/Ethereum vectors (published.txt), every length 0..299 (the rate
# is 136), rate-boundary lengths up to 65535 and random messages, frozen with
# pycryptodome's keccak and hashlib's sha3_256 as oracles (frozen/). The
# driver also checks that the fast and reference permutations and the arena
# and buffer paths agree. Then the same on x86_jit.tl's generated code
# (keccak_use_jit: AVX-512 when cpuid has it) and on its plain x86-64
# fallback, forced. Throughput: tests/crypto/bench.sh.
# usage: tests/crypto/keccak/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/drivers/keccak.tl -o "$out/keccak" >/dev/null
# the same driver on x86_jit.tl's generated permutation (keccak_use_jit)
sed 's/^fn main() -> u64 {/fn main() -> u64 {\n    keccak_use_jit();/' crypto/drivers/keccak.tl > "$out/jit.tl"
grep -q 'keccak_use_jit' "$out/jit.tl" || { echo "keccak: driver changed shape"; exit 1; }
"$tlc" build0 rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/jit_map.tl crypto/x86_jit.tl crypto/keccak_jit.tl "$out/jit.tl" -o "$out/keccakjit" >/dev/null
# and on the plain x86-64 code even where cpuid reports AVX-512 (xjk_ok = 2)
sed 's/^fn main() -> u64 {/fn main() -> u64 {\n    xjk_ok = 2;\n    keccak_use_jit();/' crypto/drivers/keccak.tl > "$out/plain.tl"
"$tlc" build0 rt.tl crypto/keccak.tl crypto/keccak_f.tl crypto/jit_map.tl crypto/x86_jit.tl crypto/keccak_jit.tl "$out/plain.tl" -o "$out/keccakplain" >/dev/null
vec "$here/frozen/msgs.txt.gz" | "$out/keccak" > "$out/got.txt" || { echo "keccak: driver failed"; exit 1; }
if ! cmp -s "$out/got.txt" "$here/frozen/expected.txt"; then
  diff "$out/got.txt" "$here/frozen/expected.txt" | head -5
  echo "keccak: FAIL"
  exit 1
fi
echo "keccak: $(wc -l < "$here/frozen/expected.txt") vectors pass (keccak256 + sha3-256; fast and reference permutations, arena and buffer paths agree)"
vec "$here/frozen/msgs.txt.gz" | "$out/keccakjit" > "$out/got.txt" || { echo "keccak (jit): driver failed"; exit 1; }
cmp -s "$out/got.txt" "$here/frozen/expected.txt" || { diff "$out/got.txt" "$here/frozen/expected.txt" | head -5; echo "keccak (jit): FAIL"; exit 1; }
echo "keccak (jit): $(wc -l < "$here/frozen/expected.txt") vectors pass (x86_jit.tl's code, AVX-512 when cpuid has it, against the reference permutation and the oracle)"
vec "$here/frozen/msgs.txt.gz" | "$out/keccakplain" > "$out/got.txt" || { echo "keccak (jit, plain): driver failed"; exit 1; }
cmp -s "$out/got.txt" "$here/frozen/expected.txt" || { diff "$out/got.txt" "$here/frozen/expected.txt" | head -5; echo "keccak (jit, plain): FAIL"; exit 1; }
echo "keccak (jit, plain): $(wc -l < "$here/frozen/expected.txt") vectors pass (the plain x86-64 fallback, forced)"

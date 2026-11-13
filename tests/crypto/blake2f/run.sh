#!/bin/sh
# EIP-152 blake2f vectors for src-tl/crypto/blake2f.tl: the EIP's test
# vectors 0-7 (4 malformed inputs, 4 valid), random F inputs and random
# malformed inputs from a Python F checked against hashlib.blake2b. Every
# file runs twice: on the tl0 rounds, and with b2f_jit set to
# crypto/x86_jit.tl's generated blake2b code. SLOW=1 adds slow.txt
# (8000000 rounds on both; 4294967295 rounds through the JIT only).
# usage: run.sh [TLC] [COUNT]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
count=${2:-300}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
"$tlc" build0 rt.tl crypto/blake2f.tl crypto/drivers/blake2f.tl -o "$out/d" >/dev/null
sed 's/^    return b2fd_run();/    b2f_jit = xj_blake2b_build();\n    return b2fd_run();/' crypto/drivers/blake2f.tl > "$out/jit.tl"
grep -q 'b2f_jit = xj_blake2b_build' "$out/jit.tl" || { echo "blake2f: driver changed shape"; exit 1; }
"$tlc" build0 rt.tl crypto/blake2f.tl crypto/x86_jit.tl "$out/jit.tl" -o "$out/j" >/dev/null
python3 "$here/vectors.py" "$out/random.txt" "$count" "$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" >/dev/null
fail=0
one() { # BIN FILE TAG
  r=$("$1" < "$2") || { printf '%s\n' "$r" | head -5; echo "blake2f: FAIL on $(basename "$2") ($3)"; fail=1; return 0; }
  printf '%s (%s, %s)\n' "$r" "$(basename "$2")" "$3"
}
for f in "$here/published.txt" "$out/random.txt"; do
  one "$out/d" "$f" tl0
  one "$out/j" "$f" jit
done
if [ "${SLOW:-0}" = 1 ]; then
  head -n 4 "$here/slow.txt" > "$out/slow8m.txt"
  one "$out/d" "$out/slow8m.txt" tl0
  one "$out/j" "$here/slow.txt" jit
fi
[ $fail = 0 ] || exit 1

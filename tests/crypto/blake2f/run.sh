#!/bin/sh
# EIP-152 blake2f vectors for src-tl/crypto/blake2f.tl: the EIP's test
# vectors 0-7 (4 malformed inputs, 4 valid; published.txt) and frozen random
# F inputs and malformed inputs checked against hashlib.blake2b
# (frozen/random.txt.gz). Every file runs twice: on the tl0 rounds, and with
# b2f_jit set to crypto/x86_jit.tl's generated blake2b code. SLOW=1 adds
# slow.txt (8000000 rounds on both; 4294967295 rounds through the JIT only).
# usage: tests/crypto/blake2f/run.sh [TLC]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
tlc=${1:-$root/tests/crypto/tlc.sh}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$root/src-tl"
# vec FILE: a vector file, gunzipped when it ends in .gz
vec() { case $1 in *.gz) gzip -dc "$1" ;; *) cat "$1" ;; esac; }
"$tlc" build0 rt.tl crypto/blake2f.tl crypto/drivers/blake2f.tl -o "$out/d" >/dev/null
sed 's/^    return b2fd_run();/    b2f_jit = xj_blake2b_build();\n    return b2fd_run();/' crypto/drivers/blake2f.tl > "$out/jit.tl"
grep -q 'b2f_jit = xj_blake2b_build' "$out/jit.tl" || { echo "blake2f: driver changed shape"; exit 1; }
"$tlc" build0 rt.tl crypto/blake2f.tl crypto/jit_map.tl crypto/x86_jit.tl "$out/jit.tl" -o "$out/j" >/dev/null
fail=0
one() { # BIN FILE TAG
  r=$(vec "$2" | "$1") || { printf '%s\n' "$r" | head -5; echo "blake2f: FAIL on $(basename "$2") ($3)"; fail=1; return 0; }
  printf '%s (%s, %s)\n' "$r" "$(basename "$2")" "$3"
}
for f in "$here/published.txt" "$here/frozen/random.txt.gz"; do
  one "$out/d" "$f" tl0
  one "$out/j" "$f" jit
done
if [ "${SLOW:-0}" = 1 ]; then
  head -n 4 "$here/slow.txt" > "$out/slow8m.txt"
  one "$out/d" "$out/slow8m.txt" tl0
  one "$out/j" "$here/slow.txt" jit
fi
[ $fail = 0 ] || exit 1

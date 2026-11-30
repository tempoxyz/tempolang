#!/bin/sh
# Constant time, three ways: ctlint (crypto/ctlint.tl) on the source of the
# ct_ and ct-entry functions; cttaint (crypto/cttaint.tl, run by ctx86) on
# every function a declared secret reaches, whatever its name; ctx86
# (crypto/ctx86.tl) on the machine code of both. Every rule fires on its
# planted file, and every program that links the crypto library is clean.
# usage: tests/crypto/ctlint/run.sh [TLC]   (VAL=0 skips the validator's
# program, which takes ~20 s)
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
cat crypto/*.tl | "$out/ctlint" > "$out/src.txt" || { cat "$out/src.txt"; echo "ctlint: FAIL (src-tl/crypto)"; exit 1; }
sum=$(tail -n 1 "$out/src.txt")
# the machine code and the secrets' reach: ctx86 (with cttaint) on its
# planted bugs and on every program of crypto_ctx86.run
"$tlc" build0 $(cat "$here/ctx86.files") -o "$out/ctx86" >/dev/null
cd "$root"
"$out/ctx86" tests/crypto/ctlint/x86bad.files > "$out/x86bad.txt" 2>&1 && { echo "ctx86: x86bad passed"; exit 1; }
cmp -s "$out/x86bad.txt" "$here/x86bad.expected" || { diff "$out/x86bad.txt" "$here/x86bad.expected"; echo "ctx86: FAIL (x86bad)"; exit 1; }
"$out/ctx86" tests/crypto/ctlint/cttbad.files > "$out/cttbad.txt" 2>&1 && { echo "cttaint: cttbad passed"; exit 1; }
cmp -s "$out/cttbad.txt" "$here/cttbad.expected" || { diff "$out/cttbad.txt" "$here/cttbad.expected"; echo "cttaint: FAIL (cttbad)"; exit 1; }
nx=0 tn=0 ts=0 tx=0 te=0 tu=0
for l in $(grep -v '^[#!]' src-tl/tests/crypto_ctx86.run); do
  "$out/ctx86" "$l" > "$out/x.txt" 2>&1 || { grep -v '^ctx86 .*: [0-9]* ct_ \|^cttaint [^:]*: ' "$out/x.txt"; tail -n 1 "$out/x.txt"; echo "ctx86: FAIL ($l)"; exit 1; }
  s=$(tail -n 1 "$out/x.txt" | sed 's/^cttaint [^:]*: //')
  tn=$((tn + $(echo "$s" | sed 's/ fn handle.*//')))
  ts=$((ts + $(echo "$s" | sed 's/.*, \([0-9]*\) proven at source.*/\1/')))
  tx=$((tx + $(echo "$s" | sed 's/.*, \([0-9]*\) proven at x86.*/\1/')))
  te=$((te + $(echo "$s" | sed 's/.*, \([0-9]*\) declassify, \([0-9]*\) trusted.*/\1 + \2/')))
  tu=$((tu + $(echo "$s" | sed 's/.* jumps, \([0-9]*\) unattributed.*/\1/')))
  nx=$((nx + 1))
done
# every conditional jump of a secret-handling function goes to a label a
# cost event names (an if, loop, && or ||): none unattributed
[ "$tu" = 0 ] || { echo "ctx86: FAIL ($tu conditional jumps no cost event names)"; exit 1; }
echo "ctx86: x86bad caught (4 planted); $nx programs' ct_ code branches only to the trap and loop exits, 0 unattributed jumps"
echo "cttaint: cttbad caught (10 planted); $nx programs: $tn functions handle a secret, $ts proven constant time at source, $tx at x86, $te escapes (declassify + trusted)"
# the ratchet (docs/ARCHITECTURE.md): the functions the declared secrets
# reach in these programs, every one proven at source and at x86
want=$(sed -n 's/^Ratchet: constant time >= \([0-9]*\) secret-handling functions.*/\1/p' "$root/docs/ARCHITECTURE.md")
[ -n "$want" ] || { echo "cttaint: FAIL (no 'Ratchet: constant time >= N' line in docs/ARCHITECTURE.md)"; exit 1; }
[ "$tn" -ge "$want" ] || { echo "cttaint: FAIL ($tn functions handle a secret < the ratchet's $want: a declared secret was dropped?)"; exit 1; }
[ "$ts" = "$tn" ] && [ "$tx" = "$tn" ] || { echo "cttaint: FAIL (not every secret-handling function proven)"; exit 1; }
# the validator's whole program (scripts/node-devnet/build-validator.sh's
# KEEP_SRC, its // ct- lines kept): measured, not gated yet (flow-insensitive
# taint through its shared hash and field scratch state flags public code)
if [ "${VAL:-1}" != 0 ]; then
  printf '#!/bin/sh\ncat > /dev/null\n' > "$out/notlc"; chmod +x "$out/notlc"
  if KEEP_SRC="$out/val.tl" sh scripts/node-devnet/build-validator.sh "$out/notlc" "$out/val.bin" > "$out/vb.txt" 2>&1; then
    echo "$out/val.tl" > "$out/val.list"
    "$out/ctx86" "$out/val.list" > "$out/val.txt" 2>&1 || :
    echo "cttaint (validator, measured): $(tail -n 1 "$out/val.txt" | sed 's/^cttaint [^:]*: //')"
    # its jumps no cost event names (each a violation): the ratchet
    vu=$(tail -n 1 "$out/val.txt" | sed -n 's/.* jumps, \([0-9]*\) unattributed.*/\1/p')
    wu=$(sed -n 's/^Ratchet: x86 unattributed jumps <= \([0-9]*\) in the validator.*/\1/p' "$root/docs/ARCHITECTURE.md")
    [ -n "$vu" ] && [ -n "$wu" ] || { echo "ctx86: FAIL (no unattributed count, or no 'Ratchet: x86 unattributed jumps <= N in the validator' line in docs/ARCHITECTURE.md)"; exit 1; }
    [ "$vu" -le "$wu" ] || { echo "ctx86: FAIL (validator: $vu conditional jumps no cost event names > the ratchet's $wu)"; grep 'no if, loop' "$out/val.txt" | head -20; exit 1; }
  else
    echo "cttaint (validator): its program did not build: $(tail -n 1 "$out/vb.txt")"; exit 1
  fi
fi
echo "ctlint: all 10 rules fire on bad.tl ($(tail -n 1 "$here/bad.expected" | cut -d' ' -f2-) as expected); src-tl/crypto/*.tl clean (${sum#ctlint: })"

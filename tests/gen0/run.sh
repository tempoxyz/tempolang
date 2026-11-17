#!/bin/sh
# gen0's unit tests: persistent packed field cells ("node slot C = N field
# OFF WIDTH", src-tl/gen0.tl). packed.tl's module runs over a stub node
# (drive.tl), its words and metered calls checked; gen0 rejects each bad_*.tl.
# TL0C: the compiler (default seed/tlc).
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
D=$ROOT/tests/gen0
S=$ROOT/src-tl
TL0C=${TL0C:-$ROOT/seed/tlc}
T=$(mktemp -d "${TMPDIR:-/tmp}/tlgen0.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
fail=0
for f in $S/rt.tl $S/sys.tl $S/u256.tl $S/num.tl $S/lex.tl $S/parse.tl $S/prover.tl $S/check.tl $S/x86.tl $S/flow.tl $S/gen.tl $S/gen0.tl $S/drivers/gen0.tl; do cat "$f"; echo; done > "$T/gen0.src"
"$TL0C" build0 < "$T/gen0.src" > "$T/gen0" 2> "$T/err" || { echo "FAIL gen0 build: $(head -c 300 "$T/err")"; exit 1; }
chmod +x "$T/gen0"
"$T/gen0" "$D/packed.tl" tlp > "$T/mod.tl" || { echo "FAIL gen0 packed: gen0 rejects it"; exit 1; }
for f in $S/rt.tl $S/sys.tl $S/exec/word.tl $S/node/pc_lg.tl $T/mod.tl $D/drive.tl; do cat "$f"; echo; done > "$T/t.src"
"$TL0C" build0 < "$T/t.src" > "$T/t" 2> "$T/err" || { echo "FAIL gen0 packed: build: $(head -c 300 "$T/err")"; exit 1; }
chmod +x "$T/t"
if "$T/t" > "$T/out"; then echo "PASS gen0 packed: persistent packed fields"; else echo "FAIL gen0 packed: checks (number got want): $(cat "$T/out")"; fail=1; fi
for b in "$D"/bad_*.tl; do
  if "$T/gen0" "$b" tlp > /dev/null 2>&1; then echo "FAIL gen0 accepts $(basename "$b")"; fail=1; else echo "PASS gen0 rejects $(basename "$b")"; fi
done
exit $fail

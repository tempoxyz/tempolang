#!/bin/sh
# Translation validation of the tl-ledger x86-64 backend (src-tl/tv.tl) with
# no cargo: builds the validator with a tl0 compiler and runs it on every
# program given (default: examples/*.tl, tests/*.tl and, when present, the
# inputs of the gen goldens in tests/golden/gen.tar.gz), then on one-byte mutants of the examples.
#
#   TL0C=path/to/tl0c scripts/tv.sh [file.tl ...]
#
# TL0C reads one program on stdin (each file followed by a newline and a
# 0x1c file separator, so each file keeps its own module mode) and
# writes the ELF to stdout, run as "$TL0C build0" (default seed/tlc). Programs gen.tl refuses to
# compile are skipped. Exits 1 if any op fails validation.
set -u
cd "$(dirname "$0")/.."
TL0C="${TL0C:-seed/tlc}"
OUT="${TL_TV_OUT:-target/tv}"
mkdir -p "$OUT"
for f in rt.tl sys.tl u256.tl lex.tl parse.tl x86.tl errs.tl gen.tl tv.tl drivers/tv.tl; do cat "src-tl/$f"; printf '\n\034'; done | "$TL0C" build0 > "$OUT/tv.tmp" || exit 1
chmod +x "$OUT/tv.tmp" && mv "$OUT/tv.tmp" "$OUT/tv"
if [ $# = 0 ]; then
    set -- examples/*.tl tests/*.tl
    rm -rf "$OUT/golden"; sh scripts/golden.sh unpack "$OUT/golden"
    for g in "$OUT"/golden/gen/*.in; do [ -f "$g" ] && set -- "$@" "$g"; done
fi
progs=0; ops=0; tot=0; bad=0
for f in "$@"; do
    out=$("$OUT/tv" < "$f" 2>&1)
    code=$?
    if [ "$out" = err ]; then continue; fi
    line=$(printf '%s\n' "$out" | grep '^tv validated')
    v=$(printf '%s\n' "$line" | awk '{print $3}')
    progs=$((progs + 1)); ops=$((ops + ${v%/*})); tot=$((tot + ${v#*/}))
    if [ $code != 0 ]; then bad=$((bad + 1)); echo "FAIL $f"; printf '%s\n' "$out" | grep FAIL; fi
done
echo "tv: $ops/$tot ops of $progs programs translation-validated"
for f in examples/tip20_core.tl tests/cover.tl; do
    "$OUT/tv" mutate < "$f" | grep '^tv mutants' | sed "s|^|$f: |"
done
# Commutative operand order: swapping a + b, a == b, a != b in the source
# must still validate; swapping a - b or an order comparison must be caught.
for f in examples/tip20.tl examples/tip20_core.tl tests/cover.tl; do
    "$OUT/tv" swap < "$f" | grep '^tv swap' | sed "s|^|$f: |"
    "$OUT/tv" swap < "$f" > /dev/null || { bad=$((bad + 1)); echo "FAIL swap $f"; }
done
[ $bad = 0 ]


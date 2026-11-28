#!/bin/sh
# Build and run tlbench (src-tl/bench/tlbench.tl), the tl0 port of
# src/bin/tlbench.rs, with no cargo and no Rust tlc: the seed tl0c builds
# tlbench, which compiles the program to x86-64 with gen.tl in-process and
# times it against the tl0 interpreter.
#
#   TL0C=path/to/tl0c scripts/bench.sh [n_interp [n_native [runs [n_harness]]]]
#
# TL0C is the seed tl0c (one program on stdin, each file followed by a
# newline; the ELF on stdout); default seed/tlc. TL_BENCH_PROG picks the
# program (default examples/tip20_core.tl). The last line of the output is
# "tlbench: interp_ns median=X min=Y max=Z native_ns median=A min=B max=C runs=R".
set -eu
cd "$(dirname "$0")/.."
TL0C="${TL0C:-seed/tlc}"
PROG="${TL_BENCH_PROG:-examples/tip20_core.tl}"
OUT="${TL_BENCH_OUT:-target/tlbench}"
[ -x "$TL0C" ] || { echo "bench.sh: no tl0c at $TL0C (set TL0C)" >&2; exit 1; }
mkdir -p "$OUT"
for f in rt.tl u256.tl num.tl lex.tl parse.tl interp.tl x86.tl errs.tl gen.tl dst/native.tl bench/tlbench.tl; do
    cat "src-tl/$f"
    printf '\n\034'
done | "$TL0C" build0 > "$OUT/tlbench.tmp"
chmod +x "$OUT/tlbench.tmp"
mv "$OUT/tlbench.tmp" "$OUT/tlbench"
"$OUT/tlbench" "$@" < "$PROG"

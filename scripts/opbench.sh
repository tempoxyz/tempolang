#!/bin/sh
# opbench (src-tl/bench-backend/opbench.tl): ns per call of gen.tl's code for
# the transfer op of each program given (default examples/tip20.tl and
# examples/tip20_core.tl), net of an empty stub through the same call loop.
#
#   TL0=path/to/tlc scripts/opbench.sh [n_calls [runs [file.tl ...]]]
#
# TL0 is a stage0 tlc (tlc build0 FILES -o OUT; default tests/crypto/tlc.sh, the seed).
# Prints one "opbench: ..." line per program, in hundredths of a ns.
# OPBENCH_TF=1 benches transfer_from instead of transfer; OPBENCH_BATCH=B
# times the batched entry on B records per call (ns per record, net of a
# batched empty stub).
set -eu
cd "$(dirname "$0")/.."
TL0="${TL0:-tests/crypto/tlc.sh}"
OUT="${TL_OPBENCH_OUT:-target/opbench}"
mkdir -p "$OUT"
files=""
for f in rt.tl u256.tl num.tl lex.tl parse.tl x86.tl errs.tl gen.tl dst/store.tl dst/native.tl bench-backend/opbench.tl; do files="$files src-tl/$f"; done
"$TL0" build0 $files -o "$OUT/opbench"
n="${1:-200000}"; runs="${2:-41}"
if [ $# -gt 2 ]; then shift 2; else set -- examples/tip20.tl examples/tip20_core.tl; fi
for f in "$@"; do printf '%s: ' "$f"; "$OUT/opbench" "$n" "$runs" "${OPBENCH_TF:-0}" ${OPBENCH_BATCH:+"$OPBENCH_BATCH"} < "$f"; done

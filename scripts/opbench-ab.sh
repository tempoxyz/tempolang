#!/bin/sh
# A/B of gen.tl's code: opbench (transfer and transfer_from) with the
# tl-ledger backend sources at OLD (a git rev) against the working tree,
# interleaved in one job, each pinned to one core when PIN is set.
#
#   TL0=tests/crypto/tlc.sh [PIN=47] scripts/opbench-ab.sh OLD [reps [n_calls [runs]]]
set -eu
cd "$(dirname "$0")/.."
TL0="${TL0:-tests/crypto/tlc.sh}"
old="$1"; reps="${2:-3}"; n="${3:-200000}"; runs="${4:-41}"
out=target/opbench-ab
rm -rf "$out"; mkdir -p "$out/old/dst" "$out/new"
srcs="rt u256 num lex parse x86 errs gen dst/store dst/native"
fo=""; fn=""
for f in $srcs; do
    # errs.tl is empty at an OLD from before it (its tables were in gen.tl)
    git show "$old:src-tl/$f.tl" > "$out/old/$f.tl" 2> /dev/null || [ $f = errs ]
    fo="$fo $out/old/$f.tl"; fn="$fn src-tl/$f.tl"
done
"$TL0" build0 $fo src-tl/bench-backend/opbench.tl -o "$out/opbench-old"
"$TL0" build0 $fn src-tl/bench-backend/opbench.tl -o "$out/opbench-new"
pin=""; [ -n "${PIN:-}" ] && pin="taskset -c $PIN"
i=0
while [ $i -lt "$reps" ]; do
    for p in examples/tip20.tl examples/tip20_core.tl; do
        for tf in 0 1; do
            for v in old new; do
                printf '%s %s tf=%s: ' "$v" "$p" "$tf"
                $pin "$out/opbench-$v" "$n" "$runs" $tf < "$p"
            done
        done
    done
    i=$((i + 1))
done

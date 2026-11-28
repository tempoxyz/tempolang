#!/bin/sh
# opbench single calls against the batched entry: for each program
# (examples/tip20.tl, examples/tip20_core.tl), transfer and transfer_from,
# batch sizes B (default "0 1 16 256"; 0 = single calls), interleaved in one
# job, pinned to one core when PIN is set. All figures are in hundredths of
# a ns, per call (B = 0) or per record (B > 0); see opbench.tl.
#
#   TL0=tests/crypto/tlc.sh [PIN=47] [BATCHES="0 1 16 256"] scripts/opbench-batch.sh [reps [n_calls [runs]]]
set -eu
cd "$(dirname "$0")/.."
TL0="${TL0:-tests/crypto/tlc.sh}"
reps="${1:-2}"; n="${2:-200000}"; runs="${3:-41}"
out=target/opbench-batch
mkdir -p "$out"
files=""
for f in rt.tl u256.tl num.tl lex.tl parse.tl x86.tl errs.tl gen.tl dst/store.tl dst/native.tl bench-backend/opbench.tl; do files="$files src-tl/$f"; done
"$TL0" build0 $files -o "$out/opbench"
pin=""; [ -n "${PIN:-}" ] && pin="taskset -c $PIN"
i=0
while [ $i -lt "$reps" ]; do
    for p in examples/tip20.tl examples/tip20_core.tl; do
        for tf in 0 1; do
            for b in ${BATCHES:-0 1 16 256}; do
                printf '%s tf=%s B=%s: ' "$p" "$tf" "$b"
                $pin "$out/opbench" "$n" "$runs" "$tf" "$b" < "$p"
            done
        done
    done
    i=$((i + 1))
done

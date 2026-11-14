#!/bin/sh
# Precompile parity vectors: every tests/node/pcvec/<name>.txt (cases in the
# tl-evm-ref line protocol, oracle/evm-ref/src/main.rs) runs through the
# fee-mode statedump (handler.tl and the node precompiles src-tl/node/pc*.tl)
# and must match <name>.ref, Tempo's EVM's dump of the same cases: status,
# gas, logs and every account and slot after the transaction. Cases that call
# through a proxy contract also pin the return or revert data (the proxy
# stores success, returndatasize, keccak(returndata) and its first word).
#   sh tests/node/pcvec/run.sh TLC            check every file
#   EVM_REF=path sh tests/node/pcvec/run.sh TLC [name...]
#                                             rewrite the named refs (all
#                                             when none) from tl-evm-ref
#                                             (cargo build -p tl-evm-ref in oracle/)
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$ROOT"
D=tests/node/pcvec
TD=$(mktemp -d)
trap 'rm -rf "$TD"' EXIT INT TERM
TL0C=$ROOT/seed/tlc
NODE=$ROOT bash tests/evm/diff_fee_build.sh "$TL0C" "$TD/sd" > /dev/null
TL0C=$TL0C sh scripts/build0.sh -o "$TD/dcmp" $(bash tests/evm/files.sh src-tl/exec/drivers/diff.tl) > /dev/null
shift 2> /dev/null || true
if [ -n "${EVM_REF:-}" ]; then
  if [ $# -eq 0 ]; then set -- $(cd $D && ls *.txt | sed 's/\.txt$//'); fi
  for n in "$@"; do "$EVM_REF" < "$D/$n.txt" > "$D/$n.ref"; echo "recorded $n ($(grep -c '^case' "$D/$n.ref") cases)"; done
fi
files=0; cases=0; diffs=0
for f in $D/*.txt; do
  n=$(basename "$f" .txt)
  r=$({ "$TD/sd" run < "$f"; echo ====; cat "$D/$n.ref"; } | "$TD/dcmp" || true)
  last=$(printf '%s\n' "$r" | tail -n 1)
  echo "$n: $last"
  case $last in
    *" DIFF 0") ;;
    *) printf '%s\n' "$r" | grep -v '^CASES' | head -20; diffs=$((diffs + 1)) ;;
  esac
  c=$(echo "$last" | sed -n 's/^CASES \([0-9]*\).*/\1/p')
  files=$((files + 1)); cases=$((cases + ${c:-0}))
done
echo "files=$files cases=$cases failing_files=$diffs"
[ $diffs -eq 0 ]

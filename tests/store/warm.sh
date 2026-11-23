#!/bin/sh
# store/warm.tl's entries (a disk store reader's reads handed to the owner,
# node/state_disk.tl with TL_SPLITVAL=1): src-tl/tests/warm_test.tl.
#   0  as warm.tl runs: lookups return what was noted or "not known", never
#      at a view older than the entry, never a key not noted
#   1  canary, the view check off: caught (an entry newer than the view used)
# Usage: sh tests/store/warm.sh [SEEDS]   (default 3)
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
SEEDS=${1:-3}
T=${TMPDIR:-/tmp}/tl-store-warm.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
"$TLC" build0 src-tl/rt.tl src-tl/rlp.tl src-tl/lib/mem.tl $S/lines.tl $S/warm.tl src-tl/tests/warm_test.tl -o "$T/warm_test" >/dev/null || { echo "store warm build FAILED"; exit 1; }
fail=0
s=1
while [ "$s" -le "$SEEDS" ]; do
  for m in 0 1; do
    out=$("$T/warm_test" "$m" "$s" 2>&1 | tail -1)
    case "$out" in
      *" ok=1") echo "store warm ok   seed=$s $out" ;;
      *) echo "store warm FAIL seed=$s $out"; fail=1 ;;
    esac
  done
  s=$((s + 1))
done
exit $fail

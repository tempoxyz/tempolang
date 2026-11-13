#!/bin/sh
# Deterministic media-damage scenarios for kv.tl (drivers/kv_scen.tl):
# rotted newest superblock, newest commit damaged in one or both log
# copies, a stale page of an older gen, a stale superblock behind commits
# of the older gen, an acknowledged commit lost mid-log in both copies. Each must be detected (or, for one
# damaged copy, recovered exactly), and canaries 6, 7 and 9 must each let
# theirs through.
set -eu
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
OUT=${TMPDIR:-/tmp}/kv_scen.$$
"$TLC" build0 src-tl/rt.tl src-tl/store/kv_rng.tl src-tl/store/simdisk.tl src-tl/store/kv.tl \
    src-tl/store/drivers/kv_scen.tl -o "$OUT" >/dev/null
fail=0
for c in 0 6 7 9; do
    if out=$("$OUT" $c); then echo "kv_scen canary=$c ok"; else printf '%s\n' "$out"; echo "kv_scen canary=$c FAIL"; fail=1; fi
done
rm -f "$OUT"
[ $fail = 0 ] && echo "kv_scen ok"
exit $fail

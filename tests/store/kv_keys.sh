#!/bin/sh
# Model test of kv.tl's variable-length keys and values through the node
# cache: random puts/deletes over prefix-heavy keys, commits, checkpoints
# and reopens against a byte-wise model (gets, ordered cursor walk, seeks
# vs brute force, kv_verify), with the default pool and with pools small
# enough that nodes are evicted and the dirty budget forces checkpoints
# (args: pool budget lazy).
set -eu
cd "$(dirname "$0")/../.."
TLC=${TLC:-target/release/tlc}
OUT=${TMPDIR:-/tmp}/kv_keys.$$
"$TLC" build0 src-tl/rt.tl src-tl/store/kv_rng.tl src-tl/store/simdisk.tl \
    src-tl/store/kv.tl src-tl/store/drivers/kv_keys.tl -o "$OUT" >/dev/null
fail=0
for a in "" "64" "32 8" "16 4" "24 6 1"; do
    if out=$("$OUT" $a); then echo "kv_keys pool='$a' $out"; else echo "kv_keys pool='$a' FAIL: $out"; fail=1; fi
done
rm -f "$OUT"
[ $fail = 0 ] && echo "kv_keys ok"
exit $fail

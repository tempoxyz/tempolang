#!/bin/sh
# Deterministic zero-load regression test for live delta-layer zeroing in
# store/v2_delta.tl (v2l_oldest stale v2l_next in non-owner readers +
# v2l_reclaim treating a backward pin bound as a 16 GiB ring wrap):
#   - Mode 1: reader L advances to a settled empty view (v2l_n == 0) and calls
#     v2e_reserve(); verifies the reserved pin is >= the settled next id and
#     S's next v2l_reclaim() does not punch live layers or halt v2m_merge (115).
#   - Mode 2: reader L writes a stale pin (id 0, as if preempted in
#     v2e_advance_lim before v2l_pin_set) after v2l_pz advanced; verifies S's
#     next v2l_reclaim() does not wrap-punch live layers or halt v2m_merge (115).
#   - Canaries: v2l_canary=4 (Mode 1) and v2l_canary=5 (Mode 2) must both fail.
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
T=${TMPDIR:-/tmp}/tl-store-v2l-repro.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
# shellcheck disable=SC2046
"$TLC" build0 $(bash scripts/list.sh src-tl/tests/v2l_repro.files | sed 's|^|src-tl/|') -o "$T/repro" >/dev/null || { echo "v2l_repro build FAILED"; exit 1; }
fail=0
for m in 1 2; do
    out=$("$T/repro" "$m" "$T/m$m.v2" 0 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "v2l_repro FAIL mode $m rc=$rc: $out"
        fail=1
    else
        echo "v2l_repro ok mode $m: $out"
    fi
done
for mc in "1 4" "2 5"; do
    set -- $mc
    m=$1; c=$2
    out=$("$T/repro" "$m" "$T/c$c.v2" "$c" 2>&1); rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "v2l_repro FAIL canary $c (mode $m) was not caught: $out"
        fail=1
    else
        echo "v2l_repro ok canary $c (mode $m) caught rc=$rc: $out"
    fi
done
[ "$fail" -eq 0 ] && echo "v2l_repro: ok" || echo "v2l_repro: FAILED"
exit "$fail"

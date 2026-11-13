#!/usr/bin/env bash
# zpc lane differential test: builds the Rust probe (zone-precompiles at the pinned zones checkout,
# path deps, shares the zones target dir) and the tl drivers, then compares their outputs at every
# Tempo fork. Usage: src-tl/spf/drivers/zpc_compare.sh [ZONES_DIR]  (default ../1135798703 next to this repo)
set -euo pipefail
cd "$(dirname "$0")/../../.."
root=$(pwd)
zones=${1:-$root/../1135798703}
probe=$root/src-tl/spf/drivers/zpc_probe
work=$(mktemp -d)
sed "s#@ZONES@#$zones#g" "$probe/Cargo.toml.in" > "$work/Cargo.toml"
cp -r "$probe/src" "$work/src"
cp "$zones/Cargo.lock" "$work/Cargo.lock"
(cd "$work" && CARGO_TARGET_DIR="$zones/target" cargo build -j2 -q)
src-tl/spf/drivers/zpc_build.sh "$work/t_tip20" src-tl/spf/drivers/zpc_stubs.tl src-tl/spf/drivers/zpc_t_tip20.tl >/dev/null
src-tl/spf/drivers/zpc_build.sh "$work/t_script" src-tl/spf/drivers/zpc_t_script.tl >/dev/null
fail=0
for sp in G T0 T1 T1A T1B T1C T2 T3 T4 T5 T6 T7 T8 T9 T10 T11 T12 T13; do
    "$zones/target/debug/zpc-probe" $sp | grep -v '^tip\|^outbox\|^inbox\|^portal' \
        | sed 's/^xfer_burn None/xfer_brn 0/; s/^init true/init 0/; s/^mint true/mint 0/' > "$work/r20_$sp"
    "$work/t_tip20" $sp > "$work/t20_$sp"
    (cd "$work" && "$zones/target/debug/inbox" $sp > "$work/ri_$sp")
    "$work/t_script" < /tmp/zpc_s_$sp.txt > "$work/ti_$sp"
    if cmp -s "$work/r20_$sp" "$work/t20_$sp" && cmp -s "$work/ri_$sp" "$work/ti_$sp"; then
        echo "$sp ok"
    else
        echo "$sp DIFF"; diff "$work/r20_$sp" "$work/t20_$sp" | head; diff "$work/ri_$sp" "$work/ti_$sp" | head
        fail=1
    fi
done
exit $fail


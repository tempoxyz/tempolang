#!/bin/sh
# Equivalence (docs/TYPES_LEDGER.md, "Verification track"): functions
# proven to compute what a reference computes. Rows of
# tests/equiv/registry.txt (fn|file|reference|prover|bound|driver; each
# driver runs in a test group) and the op functions of the gen0 modules the
# node links (src-tl/node/pc_lg_*.tl, their N_OPS), which scripts/tv0.sh
# translation-validates against interp.tl in GROUP=tv. Fails (exit 1) when
# a row names a function its file does not define. Its ratchet is
# docs/ARCHITECTURE.md's "Equivalence ratchet: equivalence >= N". Also
# prints the floor scripts/tvx.sh holds for tl0c's x86 (GROUP=tv runs it;
# this meter does not).
set -eu
T=$METER_DIR
doc=docs/ARCHITECTURE.md
ereg=tests/equiv/registry.txt
bad=0
if [ -f "$ereg" ]; then
    grep -v '^#' "$ereg" | grep -v '^[[:space:]]*$' > "$T/eq" || :
else
    : > "$T/eq"
fi
while IFS='|' read -r efn efile _ _ _ _; do
    if ! grep -q "fn $efn(" "src-tl/$efile" 2> /dev/null; then
        echo "equiv: $ereg names $efn, which src-tl/$efile does not define" >&2
        bad=1
    fi
done < "$T/eq"
rows=$(awk -F'|' '!seen[$1 "|" $2]++' "$T/eq" | wc -l | tr -d ' ')
unb=$(awk -F'|' '!seen[$1 "|" $2]++ && $5 ~ /^unbounded/' "$T/eq" | wc -l | tr -d ' ')
ops=$(cat src-tl/node/pc_lg_*.tl 2> /dev/null | sed -n 's/^const tlg_[A-Za-z0-9_]*_N_OPS = \([0-9]*\);.*/\1/p' | awk '{ s += $1 } END { print s + 0 }')
all=$(cat $(cat "$T/files") | grep -c '^\(@.* \)\{0,1\}fn [A-Za-z_]' || :)
n=$((rows + ops))
tvw=$(sed -n 's/^tvx ratchet (scripts\/tvx.sh, not meter.sh): validated >= \([0-9]*\) functions of the validator build.*/\1/p' "$doc" | head -1)
[ -z "$tvw" ] || echo "translation validation: tl0c's x86 against the tl0 source for >= $tvw functions of the validator build (scripts/tvx.sh, every path; GROUP=tv holds that floor)"
echo "meter equivalence $n functions $(awk -v a="$n" -v b="$all" 'BEGIN { printf "%.2f%%", b ? 100 * a / b : 0 }') of $all src-tl functions: $ops gen0 module ops (tv0, symbolic, all paths), $rows registry rows ($unb unbounded, $((rows - unb)) bounded)"
exit $bad

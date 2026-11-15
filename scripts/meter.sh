#!/bin/sh
# The checked-lines meter (docs/ARCHITECTURE.md, "Checks on by default"):
# every tl0 file under src-tl/ but src-tl/tests/ and src-tl/bench*/, read
# by tlc meter0 (src-tl/tl0c/checked.tl), its function lines counted as
# checked (by default or @total), @trusted, or legacy (a file marked
# @legacy;, not checked yet).
#
#   scripts/meter.sh           totals, per directory, and the trusted rows
#   scripts/meter.sh --check   also the ratchet: exit 1 if the checked share
#                              is below ARCHITECTURE.md's "Ratchet: checked
#                              >= X%" line, or if the @trusted functions
#                              differ from its trusted table
#   scripts/meter.sh --rows    only the trusted table's rows
#
# The compiler is $TL0C (default seed/tlc). The meter only lexes: the builds
# are what check that a checked function passes, and every src-tl file is
# in some build CI runs.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
tlc=${TL0C:-$root/seed/tlc}
doc=docs/ARCHITECTURE.md
mode=${1:-}
T=$(mktemp -d "${TMPDIR:-/tmp}/meter.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
find src-tl -name '*.tl' ! -path 'src-tl/tests/*' ! -path 'src-tl/bench*' | LC_ALL=C sort > "$T/files"
while read -r f; do
    echo "F $f"
    "$tlc" meter0 < "$f" || { echo "meter: tlc meter0 rejected $f" >&2; exit 1; }
done < "$T/files" > "$T/raw"
# Rows: | `path` | `function` or (module) | reason |
awk '
/^F / { f = $2; next }
/^t / { n = $2; r = $0; sub(/^t [^ ]+ /, "", r); printf "| `%s` | `%s` | %s |\n", f, n, r; next }
/^m / { r = $0; sub(/^m /, "", r); printf "| `%s` | (module) | %s |\n", f, r; next }
' "$T/raw" > "$T/rows"
if [ "$mode" = --rows ]; then cat "$T/rows"; exit 0; fi
awk '
function pct(a, b) { return b ? sprintf("%.1f%%", 100 * a / b) : "-" }
/^F / { f = $2; d = f; sub(/^src-tl\//, "", d); if (d ~ /\//) sub(/\/.*/, "", d); else d = "(top)"; next }
/^C / { c[d] += $2; t[d] += $4; l[d] += $6; C += $2; TT += $4; L += $6; next }
END {
    N = C + TT + L
    printf "checked %d %s\ntrusted %d %s\nlegacy %d %s\ntotal %d\n", C, pct(C, N), TT, pct(TT, N), L, pct(L, N), N
    for (k in c) printf "dir %s checked %d trusted %d legacy %d (%s checked)\n", k, c[k], t[k], l[k], pct(c[k], c[k] + t[k] + l[k]) | "LC_ALL=C sort"
    close("LC_ALL=C sort")
    # the share in tenths of a percent, rounded down, for the ratchet
    printf "share %d\n", N ? int(1000 * C / N) : 0
}' "$T/raw" > "$T/sum"
grep -v '^share ' "$T/sum"
echo "trusted functions: $(wc -l < "$T/rows")"
cat "$T/rows"
[ "$mode" = --check ] || exit 0
share=$(sed -n 's/^share //p' "$T/sum")
want=$(sed -n 's/^Ratchet: checked >= \([0-9]*\)\.\([0-9]\)% .*/\1\2/p' "$doc" | head -1)
# in tenths, without leading zeros (0.9% is 9, not octal 09)
want=$(echo "$want" | sed 's/^0*\([0-9]\)/\1/')
[ -n "$want" ] || { echo "meter: FAIL: no 'Ratchet: checked >= X.Y% ...' line in $doc" >&2; exit 1; }
ok=0
if [ "$share" -lt "$want" ]; then
    echo "meter: FAIL: checked share $((share / 10)).$((share % 10))% is below the ratchet's $((want / 10)).$((want % 10))% ($doc): check the new code, or lower the ratchet there with a reason" >&2
    ok=1
fi
sed -n '/<!-- trusted:begin -->/,/<!-- trusted:end -->/p' "$doc" | grep '^| `' > "$T/doc_rows" || :
if ! cmp -s "$T/rows" "$T/doc_rows"; then
    echo "meter: FAIL: the @trusted functions differ from $doc's trusted table (< source, > doc):" >&2
    diff "$T/rows" "$T/doc_rows" >&2 || :
    ok=1
fi
[ $ok = 0 ] && echo "meter: ok: checked $((share / 10)).$((share % 10))% >= $((want / 10)).$((want % 10))%, trusted table current"
exit $ok

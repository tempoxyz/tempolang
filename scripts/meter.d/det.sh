#!/bin/sh
# Determinism (tl0c/det.tl; docs/HILLCLIMB.md, "Implemented: determinism"):
# function lines of @deterministic files and functions, per directory, and
# the files that carry the @nondeterministic escape. Its ratchet is
# docs/ARCHITECTURE.md's "Determinism ratchet: deterministic >= N".
set -eu
awk '
function pct(a, b) { return b ? sprintf("%.1f%%", 100 * a / b) : "-" }
/^F / { d = $2; sub(/^src-tl\//, "", d); if (d ~ /\//) sub(/\/.*/, "", d); else d = "(top)"; next }
/^C / { n = $2 + $4 + $6; tot[d] += n; N += n; next }
/^D / { dd[d] += $2; DD += $2; if ($3 == 1) { E++; ed[d]++ } next }
END {
    for (k in dd) if (dd[k] || ed[k]) printf "detdir %s deterministic %d of %d (%s)%s\n", k, dd[k], tot[k], pct(dd[k], tot[k]), (ed[k] ? sprintf(", escapes %d", ed[k]) : "") | "LC_ALL=C sort"
    close("LC_ALL=C sort")
    printf "meter deterministic %d lines %s of function lines, %d escape files\n", DD, pct(DD, N), E
}' "$METER_DIR/raw"

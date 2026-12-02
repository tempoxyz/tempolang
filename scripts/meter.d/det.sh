#!/bin/sh
# Determinism (tl0c/det.tl; docs/HILLCLIMB.md, "Implemented: determinism" and
# "Default on: node/, exec/, store/, xe/"): function lines of @deterministic
# files and functions, less the world's seam functions (a world item of
# their own file names them) and the escaped ones, per directory; the
# escapes (@nondeterministic("why") files and functions) and their lines;
# and the files of the determinism scope that carry neither marker.
# Ratchets in docs/ARCHITECTURE.md: "Determinism escape ratchet: det_escaped
# <= N", "Determinism scope ratchet: det_unmarked <= 0" and "Determinism
# consensus ratchet: det_consensus_gap <= N", each a count of lines or
# files not checked, so deleting code never raises one. The deterministic
# lines and their share of all function lines are a detinfo line, not a
# meter: deleting checked code lowers both (a share D/N falls whenever
# deleted lines are more deterministic than the rest), and deleting code is
# progress (its directories are the "Determinism scope:"
# line's; a file there but under drivers/ that has functions and neither
# @deterministic; nor @nondeterministic("why"); is unmarked).
#
# The consensus path: the scope's files but drivers/ and the files the
# "Off the consensus path:" line names (shell patterns under src-tl/, such
# as node/rpc_*.tl). Its gap is every function line there that is neither
# deterministic nor the world's (a seam function): escaped functions and
# files, unmarked files. "Determinism consensus ratchet: det_consensus_gap
# <= N" only goes down; at 0 every consensus-path line is checked.
# detcons lines give the share per directory, deterministic over function
# lines less seams.
set -eu
scope=$(sed -n 's/^Determinism scope: \([a-z0-9 ]*\)(.*/\1/p' docs/ARCHITECTURE.md | head -1)
off=$(sed -n 's/^Off the consensus path: \([a-z0-9_ ./*]*\)(.*/\1/p' docs/ARCHITECTURE.md | head -1)
# every metered file an off-path pattern names (set -f: the patterns are
# matched here, not by the shell)
: > "$METER_DIR/detoff"
while read -r f; do
    r=${f#src-tl/}
    set -f
    for p in $off; do
        case $r in $p) echo "$f" >> "$METER_DIR/detoff"; break ;; esac
    done
    set +f
done < "$METER_DIR/files"
awk -v SCOPE="$scope" -v OFF="$off" '
function pct(a, b) { return b ? sprintf("%.1f%%", 100 * a / b) : "-" }
FILENAME ~ /detoff$/ { isoff[$1] = 1; next }
/^F / { f = $2; d = f; sub(/^src-tl\//, "", d); if (d ~ /\//) sub(/\/.*/, "", d); else d = "(top)"; next }
/^C / { n = $2 + $4 + $6; fl = n; tot[d] += n; N += n; next }
/^D / {
    dd[d] += $2; DD += $2
    # escapes: the lines of an escaped file and of escaped functions
    if ($3 == 1) { E++; ed[d]++; XL += fl; xl[d] += fl }
    EF += $4; ef[d] += $4; XL += $5; xl[d] += $5
    SL += $6
    # the scope: every file there but drivers/ with functions has a mode
    if ((" " SCOPE " ") ~ (" " d " ") && f !~ /\/drivers\// && $7 == 0 && fl > 0) { printf "detunmarked %s\n", f; U++ }
    # the consensus path: its deterministic lines and its gap
    if ((" " SCOPE " ") ~ (" " d " ") && f !~ /\/drivers\// && !(f in isoff)) {
        g = fl - $6 - $2
        cd[d] += $2; cg[d] += g; CD += $2; CG += g
        if (g > 0) printf "detgap %s %d\n", f, g
    }
    next
}
END {
    for (k in dd) if (dd[k] || ed[k] || ef[k]) printf "detdir %s deterministic %d of %d (%s)%s%s%s\n", k, dd[k], tot[k], pct(dd[k], tot[k]), (ed[k] ? sprintf(", escapes %d", ed[k]) : ""), (ef[k] ? sprintf(", escaped functions %d", ef[k]) : ""), ((ed[k] || ef[k]) ? sprintf(", escaped lines %d", xl[k]) : "") | "LC_ALL=C sort"
    close("LC_ALL=C sort")
    printf "detinfo deterministic %d of %d function lines (%s; seams %d lines), informational: the gaps are the ratchets\n", DD, N, pct(DD, N), SL
    printf "meter det_escaped %d lines escaped: %d files, %d functions\n", XL, E, EF
    for (k in cd) printf "detcons %s deterministic %d of %d (%s)\n", k, cd[k], cd[k] + cg[k], pct(cd[k], cd[k] + cg[k]) | "LC_ALL=C sort"
    close("LC_ALL=C sort")
    printf "meter det_consensus_gap %d lines on the consensus path not checked deterministic (%s checked; off the path: %s)\n", CG, pct(CD, CD + CG), OFF
    printf "meter det_unmarked %d files in the determinism scope (%s) without @deterministic; or @nondeterministic\n", U, SCOPE
}' "$METER_DIR/detoff" "$METER_DIR/raw"

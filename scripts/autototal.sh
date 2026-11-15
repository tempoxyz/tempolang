#!/bin/bash
# Coverage driver for checks on by default (docs/ARCHITECTURE.md, "Checks on
# by default"): which functions of a build tlc check0 already proves, and
# what blocks the rest.
#
#   scripts/autototal.sh LIST [REGEX]          report only
#   scripts/autototal.sh --apply LIST [REGEX]  also mark @total every
#                                              function that checks
#
# LIST is a build list (paths under src-tl/, as src-tl/tlc.files), or
# several separated by ":" (the first is reported, --apply keeps a mark
# only where every one checks: inferred global ranges are per build); only
# files matching REGEX (default: all) are reported and edited. --apply adds
# @total to each function with no unproven trap site, then drops the mark
# again from every function a check fails in (a call to an unchecked
# function, 66, is the usual one), until the build checks clean, so a
# function keeps @total only when it is proven. The report lists per file
# the share of trap sites proven, the blockers of the unchecked functions by
# kind (the "site L kind K" lines of check0), and the functions one or two
# sites short of checking. The compiler is $TL0C (default seed/tlc).
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
tlc=${TL0C:-$root/seed/tlc}
apply=0
[ "${1:-}" = --apply ] && { apply=1; shift; }
[ $# -ge 1 ] || { echo "usage: scripts/autototal.sh [--apply] LIST [REGEX]" >&2; exit 2; }
list=$1; edit=${2:-.}
T=$(mktemp -d "${TMPDIR:-/tmp}/autototal.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
# the check0 report of every build in LIST (colon-separated build lists),
# each line with its file and line: F (function), S (unproven site), V
# (violation); a mark stays only where every build checks it
run() {
    : > "$T/loc"; : > "$T/rep"
    for l in $(echo "$list" | tr ':' ' '); do
        files=$(cat "$l")
        : > "$T/map"; off=0
        for f in $files; do n=$(wc -l < "src-tl/$f"); echo "$off $n $f" >> "$T/map"; off=$((off + n + 1)); done
        (for f in $files; do cat "src-tl/$f"; printf '\n\034'; done) | "$tlc" check0 > "$T/rep1" 2>&1
        cat "$T/rep1" >> "$T/rep"
        awk 'NR == FNR { o[NR] = $1; n[NR] = $2; p[NR] = $3; m = NR; next }
        function loc(L,  i) { for (i = 1; i <= m; i++) if (o[i] < L && L <= o[i] + n[i] + 1) return p[i] " " (L - o[i]); return "? 0" }
        $1 == "fn" { print "F", loc($4), $2, $8, $10, $12, ($0 ~ /@total/) ? 1 : 0, ($0 ~ /@trusted/) ? 1 : 0; next }
        $1 == "site" { print "S", loc($2), $4; next }
        $1 == "violation" { print "V", loc($4), $2; next }' "$T/map" "$T/rep1" >> "$T/loc"
        [ "$all" = 1 ] || break
    done
}
all=0
run
if [ $apply = 1 ]; then
    all=1
    : > "$T/marked"
    awk '$1 == "F" && $6 == 0 && $7 == 0 && $8 == 0 && $9 == 0 { print $2, $3 }' "$T/loc" > "$T/cand"
    while read -r f l; do
        echo "$f" | grep -qE "$edit" || continue
        if sed -n "${l}p" "src-tl/$f" | grep -qE '(^|[ )])(priv )?fn [A-Za-z0-9_]+\('; then
            sed -i -E "${l}s/(^|[ )])((priv )?fn [A-Za-z0-9_]+\()/\1@total \2/" "src-tl/$f"
            echo "$f $l" >> "$T/marked"
        fi
    done < "$T/cand"
    for it in $(seq 1 60); do
        run
        awk '$1 == "V" { print $2, $3 }' "$T/loc" > "$T/vl"
        [ -s "$T/vl" ] || break
        # each violation drops the mark of the marked function around it
        # the function around it (the last one of its file starting at or
        # before it): dropped when it is one this run marked
        awk '$1 == "F" { print $2, $3 }' "$T/loc" > "$T/fns"
        nd=0
        while read -r f l; do
            h=$(awk -v F="$f" -v l="$l" '$1 == F && $2 <= l { if ($2 > b) b = $2 } END { print b + 0 }' "$T/fns")
            grep -qx "$f $h" "$T/marked" || continue
            sed -i -E "${h}s/@total ((priv )?fn )/\1/" "src-tl/$f"
            awk -v F="$f" -v h="$h" '!($1 == F && $2 == h)' "$T/marked" > "$T/m2"; mv "$T/m2" "$T/marked"
            nd=$((nd + 1))
        done < "$T/vl"
        [ $nd -gt 0 ] || { echo "autototal: violations outside the functions it marked:" >&2; grep '^violation' "$T/rep" | head -5 >&2; exit 1; }
    done
    echo "marked $(wc -l < "$T/marked") functions @total"
    all=0
    run
fi
# report
awk -v E="$edit" '
BEGIN { split("+ - * / % << >> index shift-count carry store8 syscall u8-store fuel raw pre", K, " ") }
$1 == "F" && $2 ~ E { nf++; fn[nf] = $4; ff[nf] = $2; fl[nf] = $3; tr[$2] += $5; un[$2] += $6; ok[nf] = $8; tru[nf] = $9; fs[$2]++; if ($8) fc[$2]++ }
$1 == "S" && $2 ~ E { ns++; sf[ns] = $2; sl[ns] = $3; sk[ns] = $4 }
END {
    for (i = 1; i <= ns; i++) {
        # owner: the function of that file starting last at or before the site
        b = 0; for (j = 1; j <= nf; j++) if (ff[j] == sf[i] && fl[j] <= sl[i] && (b == 0 || fl[j] > fl[b])) b = j
        if (b == 0 || ok[b] || tru[b]) continue
        blk[b]++; bk[b] = bk[b] " " K[sk[i]] "@" sl[i]; kind[K[sk[i]]]++; nb++
    }
    for (f in tr) printf "file %s fns %d checked %d sites %d proven %.1f%%\n", f, fs[f], fc[f], tr[f], tr[f] ? 100 * (tr[f] - un[f]) / tr[f] : 100
    printf "blockers %d by kind:", nb; for (k in kind) printf " %s=%d", k, kind[k]; printf "\n"
    for (j = 1; j <= nf; j++) if (!ok[j] && !tru[j]) { if (blk[j] == 0) nc++; else if (blk[j] <= 2) printf "near %s:%d %s:%s\n", ff[j], fl[j], fn[j], bk[j] }
    printf "unchecked with no unproven site (calls or recursion): %d\n", nc
}' "$T/loc" | sort

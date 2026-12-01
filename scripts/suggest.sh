#!/bin/bash
# Annotation suggestions and certificates (src-tl/tl0c/suggest.tl,
# docs/HILLCLIMB.md "Implemented: suggestions"): what tlc check0 already
# proves, offered back as the annotation to write, at FILE:LINE.
#
#   scripts/suggest.sh SRC                   the suggestions, one per line,
#                                            "suggest FILE:LINE fn NAME:
#                                            ATTR", and the counts per kind
#   scripts/suggest.sh --apply SRC           insert them into the sources,
#                                            keeping a function's only when
#                                            the build still checks and its
#                                            ELF is the same bytes
#   scripts/suggest.sh --facts SRC           each function's certificate
#                                            ("cert FILE:LINE NAME ...") and
#                                            each file's audit surface
#   scripts/suggest.sh --ledger FILE         a tl-ledger program's ops with
#                                            no facts clause: the clause
#                                            tlc facts derives for each
#   scripts/suggest.sh --ledger --apply FILE insert those clauses (tlc check
#                                            must pass and tlc gen's code
#                                            stay the same bytes)
#
# SRC is a build list (a *.files list of paths under src-tl/, as
# src-tl/tlc.files), one tl0 source file, or a whole build input (files
# joined by the 0x1c separator, as the node's build scripts feed tlc
# build0: reported only, each function mapped to the src-tl/ file that
# defines its name, "?" for a name defined more than once).
#
#   SUGGEST_KINDS=a,b  the kinds --apply inserts (default
#                      total,span,pre,pure_in,stage; "all" adds insns,
#                      which pins a bound every later change must keep)
#
# The compiler is $TL0C (default seed/tlc). Suggestions are warnings: the
# exit code is 0 unless the tools cannot run, or --apply cannot keep the
# build checking (it then restores the sources and exits 1).
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
tlc=${TL0C:-$root/seed/tlc}
case $tlc in /*) ;; *) tlc=$root/$tlc ;; esac
apply=0; mode=suggest
while [ $# -gt 1 ]; do
    case $1 in
    --apply) apply=1 ;;
    --facts) mode=facts ;;
    --ledger) mode=ledger ;;
    *) break ;;
    esac
    shift
done
[ $# = 1 ] || { echo "usage: scripts/suggest.sh [--apply|--facts|--ledger [--apply]] SRC" >&2; exit 2; }
src=$1
kinds=${SUGGEST_KINDS:-total,span,pre,pure_in,stage}
T=$(mktemp -d "${TMPDIR:-/tmp}/suggest.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM

# ---- tl-ledger: facts clauses ----
if [ $mode = ledger ]; then
    [ -f "$src" ] || { echo "suggest: no such file: $src" >&2; exit 2; }
    "$tlc" facts --suggest "$src" > "$T/fx" 2> "$T/fx.err"
    # a block: "suggest FILE:LINE op NAME: facts", then the clause as tlc
    # facts prints it ("op NAME facts {" .. "}")
    awk '/^suggest .* op .*: facts$/ { print; inb = 1; next }
    inb && /^op .* facts \{$/ { next }
    inb && /^\}$/ { inb = 0; next }
    inb { print }
    /^suggest: ops / { print }' "$T/fx"
    [ $apply = 1 ] || exit 0
    cp "$src" "$T/orig"
    "$tlc" gen "$src" "$T/gen0.bin" > /dev/null 2>&1; g0=$?
    # each clause goes right after its op's parameter list: the first line
    # at or after the op's line that ends in ")" (or ") {", split there)
    awk -v F="$T/fx" '
    BEGIN { while ((getline ln < F) > 0) {
                if (ln ~ /^suggest .* op .*: facts$/) { split(ln, a, " "); n = split(a[2], p, ":"); cur = p[n] + 0; inb = 1; c[cur] = "    facts {\n"; continue }
                if (inb && ln ~ /^op .* facts \{$/) continue
                if (inb && ln ~ /^\}$/) { c[cur] = c[cur] "    }\n"; inb = 0; continue }
                if (inb) c[cur] = c[cur] "    " ln "\n" } }
    (FNR in c) { pend = c[FNR] }
    pend != "" && /\)[ \t]*\{[ \t]*$/ { s = $0; sub(/[ \t]*\{[ \t]*$/, "", s); print s; printf "%s", pend; print "{"; pend = ""; next }
    pend != "" && /\)[ \t]*$/ { print; printf "%s", pend; pend = ""; next }
    { print }' "$src" > "$T/new" && cat "$T/new" > "$src"
    ok=1
    "$tlc" check "$src" > "$T/ck" 2>&1 || { ok=0; echo "suggest: tlc check fails with the clauses:" >&2; head -n 5 "$T/ck" >&2; }
    if [ $ok = 1 ] && [ $g0 = 0 ]; then
        if ! "$tlc" gen "$src" "$T/gen1.bin" > /dev/null 2>&1 || ! cmp -s "$T/gen0.bin" "$T/gen1.bin"; then
            ok=0; echo "suggest: tlc gen's code differs with the clauses" >&2
        fi
    fi
    if [ $ok = 0 ]; then cat "$T/orig" > "$src"; echo "suggest: $src restored" >&2; exit 1; fi
    echo "applied $(grep -c '^suggest .* op ' "$T/fx") facts clauses to $src"
    exit 0
fi

# ---- tl0: the input, and a map from its lines to FILE:LINE ----
# map: "OFFSET LINES FILE" per file of a list or of one file (file k's
# lines are OFFSET+1 .. OFFSET+LINES+1 of the input); none for a build input
edit=0
: > "$T/map"; : > "$T/defs"
case $src in
*.files)
    off=0
    for f in $(cat "$src"); do
        n=$(wc -l < "src-tl/$f"); echo "$off $n src-tl/$f" >> "$T/map"; off=$((off + n + 1))
        cat "src-tl/$f"; printf '\n\034'
    done > "$T/in"
    edit=1 ;;
*)
    [ -f "$src" ] || { echo "suggest: no such file: $src" >&2; exit 2; }
    if LC_ALL=C grep -q $'\034' "$src"; then
        cp "$src" "$T/in"
        # every name src-tl/ defines once (but its tests): name, file, line
        grep -rnE '(^|[ )])(priv )?fn [A-Za-z0-9_]+\(' --include='*.tl' src-tl | grep -v '^src-tl/tests/' |
            sed -E 's#^(src-tl/[^:]*):([0-9]+):(.*[ )]|)(priv )?fn ([A-Za-z0-9_]+)\(.*#\5 \1 \2#' |
            awk '{ n[$1]++; d[$1] = $0 } END { for (k in n) if (n[k] == 1) print d[k] }' > "$T/defs"
    else
        n=$(wc -l < "$src"); echo "0 $n $src" > "$T/map"
        { cat "$src"; printf '\n\034'; } > "$T/in"
        edit=1
    fi ;;
esac
# where: check0's suggest, cert and audit lines with FILE:LINE
where() {
    awk -v E=$edit 'FILENAME == ARGV[1] { o[++m] = $1; n[m] = $2; p[m] = $3; next }
    FILENAME == ARGV[2] { df[$1] = $2 ":" $3; dfile[$1] = $2; next }
    function loc(L, nm,  i) { if (E) { for (i = 1; i <= m; i++) if (o[i] < L && L <= o[i] + n[i] + 1) return p[i] ":" (L - o[i]); return "?:" L }
        return (nm in df) ? df[nm] : "?:" L }
    $1 == "suggest" && $3 == "fn" { nm = $4; sub(/:$/, "", nm); $2 = loc($2, nm); print; next }
    $1 == "cert" && $3 == "line" { nm = $2; $2 = loc($4, nm); $3 = nm; $4 = ""; sub(/  /, " "); print; next }
    $1 == "audit" && $2 == "file" { f = "?"; if (E && ($3 + 1) in p) f = p[$3 + 1]; else if (!E && ($5 in dfile)) f = dfile[$5]; $2 = f; $3 = ""; sub(/  /, " "); print; next }
    $1 == "suggest:" || $1 == "audit:" { print }' "$T/map" "$T/defs" -
}
check0() { # FLAG: the input's check0 report with FLAG, in $T/rep
    "$tlc" check0 $1 < "$T/in" > "$T/rep" 2>&1
    grep -q '^summary ' "$T/rep" || { echo "suggest: tlc check0 did not finish:" >&2; tail -n 3 "$T/rep" >&2; exit 2; }
}
if [ $mode = facts ]; then
    check0 --facts
    where < "$T/rep"
    exit 0
fi
check0 --suggest
where < "$T/rep" > "$T/sug"
[ $apply = 1 ] || { cat "$T/sug"; exit 0; }
[ $edit = 1 ] || { echo "suggest: --apply needs a build list or a source file, not a build input" >&2; exit 2; }

# ---- --apply ----
# the kinds to insert, grouped per function: "FILE LINE NAME<TAB>ATTR ATTR .."
awk -v K=",$kinds," '$1 == "suggest" && $3 == "fn" {
    a = $0; sub(/^[^ ]* [^ ]* fn [A-Za-z0-9_]+: /, "", a)
    k = a; sub(/\(.*/, "", k); sub(/^@/, "", k)
    if (K !~ /,all,/ && index(K, "," k ",") == 0) next
    split($2, p, ":"); nm = $4; sub(/:$/, "", nm); key = p[1] " " p[2] " " nm
    if (!(key in g)) { ord[++n] = key; g[key] = a } else g[key] = g[key] " " a }
    END { for (i = 1; i <= n; i++) print ord[i] "\t" g[ord[i]] }' "$T/sug" | grep -v '^?' > "$T/groups"
ng=$(wc -l < "$T/groups")
[ "$ng" -gt 0 ] || { echo "applied 0 suggestions"; exit 0; }
files=$(cut -f1 "$T/groups" | cut -d' ' -f1 | sort -u)
mkdir "$T/orig"
for f in $files; do mkdir -p "$T/orig/$(dirname "$f")"; cp "$f" "$T/orig/$f"; done
# the input from the sources as they are now
rebuild() {
    case $src in
    *.files) for f in $(cat "$src"); do cat "src-tl/$f"; printf '\n\034'; done > "$T/in" ;;
    *) { cat "$src"; printf '\n\034'; } > "$T/in" ;;
    esac
}
"$tlc" build0 < "$T/in" > "$T/elf0" 2> /dev/null || { echo "suggest: the build does not compile before --apply" >&2; exit 2; }
# put SET: each group's attributes inserted before its fn
put() {
    local f
    for f in $(cut -f1 "$1" | cut -d' ' -f1 | sort -u); do
        awk -F '\t' -v F="$f" 'NR == FNR { split($1, k, " "); if (k[1] == F) { A[k[2]] = $2; N[k[2]] = k[3] } next }
        (FNR in A) && match($0, "(priv )?fn " N[FNR] "\\(") { $0 = substr($0, 1, RSTART - 1) A[FNR] " " substr($0, RSTART) }
        { print }' "$1" "$f" > "$T/x" && cat "$T/x" > "$f"
    done
}
restore() { local f; for f in $files; do cat "$T/orig/$f" > "$f"; done; }
# good: the build checks (no violation but 78) and compiles to the same ELF
good() {
    rebuild
    "$tlc" check0 < "$T/in" > "$T/rep" 2>&1
    grep -q '^summary ' "$T/rep" || return 1
    grep '^violation ' "$T/rep" | grep -qv '^violation 78 ' && return 1
    "$tlc" build0 < "$T/in" > "$T/elf1" 2> /dev/null || return 1
    cmp -s "$T/elf0" "$T/elf1"
}
put "$T/groups"
if good; then
    cp "$T/groups" "$T/kept"
else
    # one function at a time: keep each group with which the build checks
    # and compiles to the same bytes
    restore
    : > "$T/kept"
    while IFS= read -r ln; do
        printf '%s\n' "$ln" > "$T/one"
        put "$T/one"
        if good; then printf '%s\n' "$ln" >> "$T/kept"; else
            restore; [ -s "$T/kept" ] && put "$T/kept"
            echo "suggest: dropped $(printf '%s' "$ln" | tr '\t' ' ')" >&2
        fi
    done < "$T/groups"
fi
good || { restore; echo "suggest: the kept suggestions do not check; sources restored" >&2; exit 1; }
na=$(awk -F '\t' '{ n += split($2, a, " @") } END { print n + 0 }' "$T/kept")
echo "applied $na suggestions to $(wc -l < "$T/kept") of $ng functions (check0 clean, ELF identical)"

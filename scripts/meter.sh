#!/bin/sh
# The checked-lines meter (docs/ARCHITECTURE.md, "Checks on by default"):
# every tl0 file under src-tl/ but src-tl/tests/ and src-tl/bench*/, read
# by tlc meter0 (src-tl/tl0c/checked.tl), its function lines counted as
# checked (by default or @total), @trusted, or legacy (a file marked
# @legacy;, not checked yet). A gen0 module that gen0 (built here from
# src-tl, as scripts/scorecard.sh builds it) regenerates byte for byte from
# the program its first line names counts as proven: its checked lines are
# generated from a program the checker proved (proven is checked besides);
# its @trusted lines count as trusted and its legacy lines as legacy, as in
# any other file.
#
#   scripts/meter.sh           totals, per directory, and the trusted rows
#   scripts/meter.sh --check   also the ratchet: exit 1 if the checked share
#                              is below ARCHITECTURE.md's "Ratchet: checked
#                              >= X%" line, or if the @trusted functions
#                              differ from its trusted table, or if more
#                              src-tl files carry @legacy; than its
#                              "Ratchet: legacy files <= N" line
#   scripts/meter.sh --rows    only the trusted table's rows
#   scripts/meter.sh --halts   only the halt meter and its ratchet (no gen0
#                              regeneration: seconds, for tests/bugrev)
#   scripts/meter.sh --halts-in FILE:FN [MAX]
#                              exit 1 when checked function FN of FILE
#                              (src-tl/...) has more than MAX (default 0)
#                              halt sites: a tests/bugrev case for one halt,
#                              exact whatever the ratchet's slack
#
# Halts (docs/ARCHITECTURE.md, "Halts are counted sites"): a checked function
# that calls a halt primitive (exit, syscall6(60 or 231, ...), or a function
# declared "fn f(..) -> !" whose every definition is one) or says @halts
# counts as halting, not checked; scripts/meter.d/halts.sh meters the halt
# sites in input-facing code.
#
# Every other meter is a file of its own, scripts/meter.d/NAME.sh, so a
# class's meter is added without touching this script or another class's
# lines. meter.sh runs each (sh FILE, from the repository root, with
# METER_DIR holding `files`, the metered .tl files, and `raw`, their
# tlc meter0 output, and TL0C); it prints any detail lines it likes and one
# summary line:
#
#   meter NAME VALUE UNIT [NOTE...]   VALUE a whole number, NAME [a-z0-9_]
#
# Its ratchet is a line of its own anywhere in docs/ARCHITECTURE.md (in the
# feature's own section, so lanes do not edit the same lines):
#
#   <Words> ratchet: NAME >= N ...    (or <= N for a count that only falls)
#
# --check fails a meter below (above) its ratchet, a meter with no ratchet
# line, a ratchet line with no meter, and a plugin that exits non-zero or
# prints no summary line. Everything ends with one block, `meters:`, one
# line a meter.
#
# The compiler is $TL0C (default seed/tlc). The meter only lexes: the builds
# are what check that a checked function passes, so every counted file must
# be in some build CI runs. Every mode but --rows exits 1, before counting,
# on a counted file that no build list (*.files, *.list) or script (*.sh,
# *.run, *.heavy, *.py, *.yml under scripts/, tests/, src-tl/ and .github/)
# names outside a comment line: by its path under src-tl/, by the part of
# its path after a variable ($S/drivers/x.tl, ${C}/x.tl), or by a glob whose
# file name starts with a literal (node/pc*.tl). Build such a file, from a
# src-tl/tests/NAME.files list if nothing else does, or delete it.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
tlc=${TL0C:-$root/seed/tlc}
doc=docs/ARCHITECTURE.md
# --no-cache (anywhere in the arguments, or METER_NO_CACHE=1): every row
# runs, none is read from the cache below, and tvx keeps its results in a
# fresh directory instead of target/tvx
mc_off=${METER_NO_CACHE:-0}
for a in "$@"; do shift; if [ "$a" = --no-cache ]; then mc_off=1; else set -- "$@" "$a"; fi; done
mode=${1:-}
hin=${2:-}
# a push gate: conflict markers fail it before anything is counted
if [ "$mode" = --check ]; then sh scripts/markers.sh || exit 1; fi
hmax=${3:-0}
T=$(mktemp -d "${TMPDIR:-/tmp}/meter.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
find src-tl -name '*.tl' ! -path 'src-tl/tests/*' ! -path 'src-tl/bench*' | LC_ALL=C sort > "$T/files"
# Halt primitives: exit and every function declared "fn f(..) -> !" (tl0c
# checks that each never returns, 183, and that every function that never
# returns says so, 225), unless some build's function of that name returns
# (a stub's).
awk '
/^[ \t]*(@.*)?fn [A-Za-z_][A-Za-z0-9_]*[ \t]*\(/ {
    l = $0; sub(/^.*fn /, "", l); n = l; sub(/[ \t]*\(.*/, "", n)
    if (l ~ /\) -> ![ \t]*\{/) b[n] = 1; else r[n] = 1
}
END { printf "exit"; for (n in b) if (!(n in r)) printf "|%s", n; printf "\n" }
' $(cat "$T/files") > "$T/halt.re"
# built: the names the build lists and scripts give, each reduced to a path
# under src-tl/ or the end of one (above), then every counted file one names
if [ "$mode" != --rows ]; then
    find scripts tests src-tl .github -type f \( -name '*.sh' -o -name '*.files' -o -name '*.list' -o -name '*.run' -o -name '*.heavy' -o -name '*.py' -o -name '*.yml' \) 2> /dev/null |
        xargs cat | grep -av '^[[:space:]]*#' | grep -aoE '[A-Za-z0-9_./{}$*-]+[.]tl([^A-Za-z0-9_]|$)' | awk '
    { t = $0; sub(/[^l]$/, "", t)
      if (index(t, "$")) { while ((i = index(t, "$")) > 0) t = substr(t, i + 1); i = index(t, "/"); if (!i) next; t = substr(t, i + 1) }
      while ((i = index(t, "src-tl/")) > 0) t = substr(t, i + 7)
      while (t ~ /^(-|\/|[.][.]?\/)/) sub(/^(-|\/|[.][.]?\/)/, "", t)
      b = t; sub(/.*\//, "", b)
      if (b == ".tl" || b ~ /^[*]/ || t ~ /[{}]/) next
      print t }' | LC_ALL=C sort -u > "$T/named"
    awk '
    NR == FNR { if (index($0, "*")) { re = $0; gsub(/[.]/, "[.]", re); gsub(/[*]/, "[^/]*", re); g[++ng] = "(^|/)" re "$" } else nm[$0] = 1; next }
    { r = $0; sub(/^src-tl\//, "", r); s = r; ok = 0
      while (!ok) { if (s in nm) ok = 1; else if ((i = index(s, "/")) > 0) s = substr(s, i + 1); else break }
      for (k = 1; !ok && k <= ng; k++) if (r ~ g[k]) ok = 1
      if (!ok) print }' "$T/named" "$T/files" > "$T/unbuilt"
    if [ -s "$T/unbuilt" ]; then
        sed 's/^/meter: FAIL: no build list or script names /; s/$/ (build it in a list CI runs, such as a src-tl\/tests\/NAME.files, or delete it)/' "$T/unbuilt" >&2
        exit 1
    fi
fi
# The class meters (scripts/meter.d/NAME.sh) run METER_JOBS at once
# (default: the machine's CPUs; 1 runs them one by one). A plugin whose text
# names none of the shared inputs below (METER_DIR's files, raw, rows, sum,
# hfn, halt.re, gen0*, named) starts now, beside the gen0 check and the
# meter0 pass; the rest start once those exist. Every plugin writes its
# output to m.NAME, m.NAME.err and m.NAME.rc, read back below in the
# plugins' sorted order, so the output and the exit code are the same as
# one at a time.
mp_early() { ! grep -Eq '(METER_DIR|[$]T|[$][{]METER_DIR[:?}]*)/(files|raw|rows|sum|hfn|halt[.]re|gen0|named)' "$1"; }
mp_jobs=${METER_JOBS:-$(nproc 2> /dev/null || echo 4)}
[ "$mp_jobs" -ge 1 ] 2> /dev/null || mp_jobs=1
# the slow ones first, so they never wait behind the quick ones
mp_slow=" tvx sxmc mem specs input_growth static_alloc nodemc "
mp_order() {
    for n in $mp_slow; do [ ! -f "scripts/meter.d/$n.sh" ] || echo "scripts/meter.d/$n.sh"; done
    for p in scripts/meter.d/*.sh; do
        [ -f "$p" ] || continue
        case "$mp_slow" in *" $(basename "$p" .sh) "*) ;; *) echo "$p" ;; esac
    done
}
# The cache: a plugin with a manifest, scripts/meter.d/NAME.inputs (a
# script printing "file PATH" and "env NAME" lines: every file and variable
# the plugin reads), keeps its output in $METER_CACHE (default
# ~/.cache/tempolang-meter, outside the repository) under the sha256 of
# this script, the plugin, the manifest, the compiler and every file and
# variable the manifest names (a missing file counted as absent). The same
# key reads it back instead of running the plugin; a manifest that fails
# means no cache for that run. Only a run that exits 0 is kept. A plugin
# with no manifest always runs.
mc_dir=${METER_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/tempolang-meter}
mc_key() {
    [ -f "scripts/meter.d/$1.inputs" ] || return 1
    sh "scripts/meter.d/$1.inputs" > "$T/mc.$1.in" 2> /dev/null || return 1
    {
        echo "tempolang meter cache 1"
        sha256sum scripts/meter.sh "scripts/meter.d/$1.sh" "scripts/meter.d/$1.inputs"
        echo "tlc $(sha256sum < "$tlc")"
        while read -r k v; do
            case $k in
            file) if [ -f "$v" ]; then sha256sum "$v"; else echo "absent $v"; fi ;;
            env) echo "env $v=$(printenv "$v" || :)" ;;
            *) return 1 ;;
            esac
        done < "$T/mc.$1.in"
    } > "$T/mc.$1.key" || return 1
    sha256sum < "$T/mc.$1.key" | cut -c1-64
}
# mc_plugin N P: run plugin P (named N) into m.N, m.N.err, m.N.rc, from the
# cache when its key is kept
mc_plugin() {
    k=
    if [ "$mc_off" != 1 ] && k=$(mc_key "$1"); then
        if [ -f "$mc_dir/$k/rc" ]; then
            cp "$mc_dir/$k/out" "$T/m.$1"; cp "$mc_dir/$k/err" "$T/m.$1.err"; cp "$mc_dir/$k/rc" "$T/m.$1.rc"
            return 0
        fi
    else
        k=
    fi
    if METER_DIR=$T TL0C=$tlc sh "$2" 9>&- > "$T/m.$1" 2> "$T/m.$1.err"; then echo 0 > "$T/m.$1.rc"; else echo $? > "$T/m.$1.rc"; fi
    # kept only with its meter line: a run whose output was lost (rc 0, no
    # line) is not replayed from the cache by every later run
    if [ -n "$k" ] && [ "$(cat "$T/m.$1.rc")" = 0 ] && grep -Eq '^meter [a-z0-9_]+ [0-9]+ ' "$T/m.$1" && mkdir -p "$mc_dir" 2> /dev/null; then
        w=$(mktemp -d "$mc_dir/.w.XXXXXX") || return 0
        cp "$T/m.$1" "$w/out"; cp "$T/m.$1.err" "$w/err"; cp "$T/m.$1.rc" "$w/rc"
        mv "$w" "$mc_dir/$k" 2> /dev/null || rm -rf "$w"
    fi
    return 0
}
if [ "$mc_off" = 1 ]; then
    TL_TVX_OUT=$T/tvx
    export TL_TVX_OUT
fi
mp_disp=
if [ "$mode" = "" ] || [ "$mode" = --check ]; then
    mkfifo "$T/pool"
    exec 9<> "$T/pool"
    mp_i=0
    while [ "$mp_i" -lt "$mp_jobs" ]; do echo >&9; mp_i=$((mp_i + 1)); done
    # mp_run 1: start the plugins that need no shared input, each as a
    # slot frees; mp_run 0: the others
    mp_run() {
        # (the loop and its wait in one subshell: the jobs are its children)
        mp_order | {
            while read -r p; do
                if mp_early "$p"; then [ "$1" = 1 ] || continue; else [ "$1" = 0 ] || continue; fi
                n=$(basename "$p" .sh)
                read -r _ <&9
                (
                mc_plugin "$n" "$p"
                echo >&9
                ) &
            done
            wait
        }
    }
    mp_run 1 &
    mp_disp=$!
    trap '[ -z "$mp_disp" ] || kill $mp_disp 2> /dev/null; rm -rf "$T"' EXIT INT TERM
fi
# proven: the gen0 modules regenerated byte-identically (scorecard.sh's
# proven-generated test)
: > "$T/gen0.ok"
grep -l '^// Generated by gen0 from ' $(cat "$T/files") > "$T/gen0.cand" 2> /dev/null || :
if [ -s "$T/gen0.cand" ] && [ "$mode" != --rows ] && [ "$mode" != --halts ] && [ "$mode" != --halts-in ]; then
    S=src-tl
    for f in $S/rt.tl $S/sys.tl $S/u256.tl $S/num.tl $S/lex.tl $S/parse.tl $S/prover.tl $S/check.tl $S/flow.tl $S/errs.tl $S/lin.tl $S/aara.tl $S/costw.tl $S/gen0.tl $S/drivers/gen0.tl; do
        cat "$f"; printf '\n\034'
    done > "$T/gen0.src"
    "$tlc" build0 < "$T/gen0.src" > "$T/gen0" 2> "$T/gen0.err" || { echo "meter: FAIL: cannot build gen0: $(head -c 300 "$T/gen0.err")" >&2; exit 1; }
    chmod +x "$T/gen0"
    # One gen0 per module, all at once (a module's check can take minutes);
    # each writes its own result, collected in the candidates' order.
    i=0
    g0_pids=
    while read -r f; do
        i=$((i + 1))
        (
        prog=$(sed -n '1s|^// Generated by gen0 from \([^:]*\):.*|\1|p' "$f")
        pre=$(sed -n 's/^const \(tlg_[A-Za-z0-9]*\(_[a-z0-9]*\)*\)_E_.*/\1/p' "$f" | head -1)
        [ -n "$pre" ] || pre=tlg_$(basename "$prog" .tl)
        if [ -f "$prog" ] && "$T/gen0" "$prog" "$pre" 2> /dev/null | cmp -s - "$f"; then
            echo "$f" > "$T/gen0.ok.$i"
        fi
        ) &
        g0_pids="$g0_pids $!"
    done < "$T/gen0.cand"
    # only these: the early meters run on meanwhile
    wait $g0_pids
    j=1
    while [ "$j" -le "$i" ]; do
        [ ! -f "$T/gen0.ok.$j" ] || cat "$T/gen0.ok.$j" >> "$T/gen0.ok"
        j=$((j + 1))
    done
fi
while read -r f; do
    if grep -qxF "$f" "$T/gen0.ok"; then echo "F $f G"; else echo "F $f"; fi
    "$tlc" meter0 < "$f" || { echo "meter: tlc meter0 rejected $f" >&2; exit 1; }
done < "$T/files" > "$T/raw"
# Rows: | `path` | `function` or (module) | reason |
awk '
/^F / { f = $2; next }
/^t / { n = $2; r = $0; sub(/^t [^ ]+ /, "", r); printf "| `%s` | `%s` | %s |\n", f, n, r; next }
/^m / { r = $0; sub(/^m /, "", r); printf "| `%s` | (module) | %s |\n", f, r; next }
' "$T/raw" > "$T/rows"
if [ "$mode" = --rows ]; then cat "$T/rows"; exit 0; fi
awk -v HREF="$T/halt.re" -v HFN="$T/hfn" '
function pct(a, b) { return b ? sprintf("%.1f%%", 100 * a / b) : "-" }
# the calls of halt primitives in a line (comments, strings and a
# declared name dropped)
function hsites(x,   k) {
    gsub(/"([^"\\]|\\.)*"/, "", x); sub(/\/\/.*/, "", x); gsub(/fn [A-Za-z_][A-Za-z0-9_]*/, "", x)
    k = 0
    while (match(x, HRE)) { k++; x = substr(x, RSTART + RLENGTH) }
    # exit and exit_group as raw syscalls
    while (match(x, /(^|[^A-Za-z0-9_])syscall6[ \t]*\([ \t]*(60|231)[ \t]*,/)) { k++; x = substr(x, RSTART + RLENGTH) }
    return k
}
BEGIN { getline hre < HREF; HRE = "(^|[^A-Za-z0-9_])(" hre ")[ \t]*\\(" }
/^F / { f = $2; g = ($3 == "G"); d = f; sub(/^src-tl\//, "", d); if (d ~ /\//) sub(/\/.*/, "", d); else d = "(top)"; nsrc = 0; next }
# h <first> <last> 2: a function the meter does not count as checked
# (@trusted, or in a @trusted or @legacy file): its halt sites count in
# halts_input too, so freeing one never looks like adding halts
/^h / && $4 == 2 {
    if (nsrc == 0) { while ((getline ln < f) > 0) src[++nsrc] = ln; close(f) }
    k = 0
    for (i = $2; i <= $3; i++) k += hsites(src[i])
    if (d ~ /^(node|store|exec|xe|net|consensus|proto|crypto|lib|world)$/) { HI += k; HT += k }
    next
}
# h <first> <last> <@halts>: a checked function; one that calls a halt
# primitive, or says it may (@halts), counts as halting, not checked
/^h / {
    if (nsrc == 0) { while ((getline ln < f) > 0) src[++nsrc] = ln; close(f) }
    k = 0
    for (i = $2; i <= $3; i++) k += hsites(src[i])
    # FILE:FN K for --halts-in
    fn = ""
    for (i = $2; i <= $3 && fn == ""; i++) if (match(src[i], /fn [A-Za-z_][A-Za-z0-9_]*/)) fn = substr(src[i], RSTART + 3, RLENGTH - 3)
    printf "%s:%s %d\n", f, fn, k > HFN
    if (k == 0 && $4 != 1) next
    n = $3 - $2 + 1
    c[d] -= n; C -= n; if (g) { p[d] -= n; G -= n }
    hl[d] += n; H += n; hs[d] += k; HS += k; HF++; if ($4 == 1) HA++
    if (d ~ /^(node|store|exec|xe|net|consensus|proto|crypto|lib|world)$/) HI += k
    next
}
/^C / && g { p[d] += $2; G += $2 }
/^C / { c[d] += $2; t[d] += $4; l[d] += $6; C += $2; TT += $4; L += $6; next }
END {
    N = C + H + TT + L
    printf "checked %d %s (no trap and no halt)\nhalts %d %s (checked functions that can stop the process: %d functions, %d halt sites, %d @halts)\ntrusted %d %s\nlegacy %d %s\ntotal %d\nproven %d %s (gen0 modules, in checked)\n", C, pct(C, N), H, pct(H, N), HF, HS, HA, TT, pct(TT, N), L, pct(L, N), N, G, pct(G, N)
    for (k in c) printf "dir %s checked %d halts %d trusted %d legacy %d (%s checked, %d halt sites)%s\n", k, c[k], hl[k], t[k], l[k], pct(c[k], c[k] + hl[k] + t[k] + l[k]), hs[k], (p[k] ? sprintf(", proven %d", p[k]) : "") | "LC_ALL=C sort"
    close("LC_ALL=C sort")
    # input-facing halt sites, for scripts/meter.d/halts.sh
    printf "haltin %d\n", HI
    printf "haltin_trusted %d\n", HT
    # the share in tenths of a percent, rounded down, for the ratchet
    printf "share %d\n", N ? int(1000 * C / N) : 0
}' "$T/raw" > "$T/sum"
grep -v '^share \|^haltin' "$T/sum"
if [ "$mode" = --halts-in ]; then
    hk=$(awk -v key="$hin" '$1 == key { print $2; exit }' "$T/hfn")
    [ -n "$hk" ] || { echo "meter: FAIL: no checked function $hin" >&2; exit 1; }
    if [ "$hk" -gt "$hmax" ]; then
        echo "meter: FAIL: $hin has $hk halt sites, more than $hmax: refuse the input with an error value instead of halting" >&2
        exit 1
    fi
    echo "meter: ok: $hin has $hk halt sites <= $hmax"
    exit 0
fi
if [ "$mode" = --halts ]; then
    # the halt meter alone, against its ratchet line
    METER_DIR=$T TL0C=$tlc sh scripts/meter.d/halts.sh > "$T/m.halts"
    cat "$T/m.halts"
    set -- $(grep '^meter halts_input ' "$T/m.halts")
    have=$3
    lim=$(sed -n 's/^[A-Z][A-Za-z -]* ratchet: halts_input <= \([0-9]*\).*/\1/p' "$doc" | head -1)
    [ -n "$lim" ] || { echo "meter: FAIL: no 'Halt ratchet: halts_input <= N' line in $doc" >&2; exit 1; }
    if [ "$have" -gt "$lim" ]; then
        echo "meter: FAIL: halts_input $have sites is not <= the ratchet's $lim ($doc): refuse the input with an error value instead of halting, or raise the ratchet there with a reason" >&2
        exit 1
    fi
    echo "meter: ok: halts_input $have <= $lim"
    exit 0
fi
echo "trusted functions: $(wc -l < "$T/rows")"
cat "$T/rows"
ok=0
# The class meters, one file each (scripts/meter.d/NAME.sh; see the top)
: > "$T/meters"
mp_run 0 &
mp_late=$!
wait "$mp_disp" "$mp_late" || :
mp_disp=
for p in scripts/meter.d/*.sh; do
    [ -f "$p" ] || continue
    n=$(basename "$p" .sh)
    if [ "$(cat "$T/m.$n.rc" 2> /dev/null || echo 1)" != 0 ]; then
        echo "meter: FAIL: $p failed: $(head -c 300 "$T/m.$n.err")" >&2
        ok=1
    fi
    grep -v '^meter ' "$T/m.$n" || :
    if grep -Eq '^meter [a-z0-9_]+ [0-9]+ ' "$T/m.$n"; then
        grep -E '^meter [a-z0-9_]+ [0-9]+ ' "$T/m.$n" >> "$T/meters"
    else
        echo "meter: FAIL: $p printed no 'meter NAME VALUE UNIT' line" >&2
        ok=1
    fi
done
share=$(sed -n 's/^share //p' "$T/sum")
want=$(sed -n 's/^Ratchet: checked >= \([0-9]*\)\.\([0-9]\)% .*/\1\2/p' "$doc" | head -1)
# in tenths, without leading zeros (0.9% is 9, not octal 09)
want=$(echo "$want" | sed 's/^0*\([0-9]\)/\1/')
cst=ok
if [ -z "$want" ]; then
    echo "meter: FAIL: no 'Ratchet: checked >= X.Y% ...' line in $doc" >&2
    want=0 cst=FAIL ok=1
elif [ "$share" -lt "$want" ]; then
    echo "meter: FAIL: checked share $((share / 10)).$((share % 10))% is below the ratchet's $((want / 10)).$((want % 10))% ($doc): check the new code, or lower the ratchet there with a reason" >&2
    cst=FAIL ok=1
fi
sed -n '/<!-- trusted:begin -->/,/<!-- trusted:end -->/p' "$doc" | grep '^| `' > "$T/doc_rows" || :
tst=ok
if ! cmp -s "$T/rows" "$T/doc_rows"; then
    echo "meter: FAIL: the @trusted functions differ from $doc's trusted table (< source, > doc):" >&2
    diff "$T/rows" "$T/doc_rows" >&2 || :
    tst=FAIL ok=1
fi
# The legacy ratchet: every .tl file under src-tl/ (tests and bench
# included) that still carries @legacy; counts, and the count may only go
# down ("Ratchet: legacy files <= N"); at 0 no @legacy; file may come back.
nleg=$(grep -rl --include='*.tl' '^@legacy;' src-tl | wc -l | tr -d ' ')
# constant time: the secret-handling functions cttaint proves (counted and
# enforced by tests/crypto/ctlint/run.sh, which needs ctx86 built)
wct=$(sed -n 's/^Ratchet: constant time >= \([0-9]*\) .*/\1/p' "$doc" | head -1)
[ -n "$wct" ] || { echo "meter: FAIL: no 'Ratchet: constant time >= N ...' line in $doc" >&2; exit 1; }
echo "meter: constant time: >= $wct secret-handling functions proven at source and x86 (tests/crypto/ctlint/run.sh)"
wleg=$(sed -n 's/^Ratchet: legacy files <= \([0-9]*\) .*/\1/p' "$doc" | head -1)
lst=ok
if [ -z "$wleg" ]; then
    echo "meter: FAIL: no 'Ratchet: legacy files <= N ...' line in $doc" >&2
    wleg=- lst=FAIL ok=1
elif [ "$nleg" -gt "$wleg" ]; then
    echo "meter: FAIL: $nleg src-tl files carry @legacy;, above the ratchet's $wleg ($doc): check the file instead (remove @legacy; and fix what check0 reports)" >&2
    lst=FAIL ok=1
elif [ "$nleg" -lt "$wleg" ]; then
    echo "meter: note: $nleg @legacy; files, below the ratchet's $wleg: lower it in $doc"
fi
# Each class meter against its ratchet line, "<Word> ratchet: NAME >= N"
# (or <= N), anywhere in the doc; every ratchet line names a meter.
grep -E '^[A-Z][A-Za-z -]* ratchet: [a-z0-9_]+ (>=|<=) [0-9]+' "$doc" | sed -E 's/^[A-Z][A-Za-z -]* ratchet: ([a-z0-9_]+) (>=|<=) ([0-9]+).*/\1 \2 \3/' > "$T/ratchets" || :
: > "$T/mst"
while read -r _ name val unit note; do
    op=$(awk -v n="$name" '$1 == n { print $2; exit }' "$T/ratchets")
    lim=$(awk -v n="$name" '$1 == n { print $3; exit }' "$T/ratchets")
    st=ok r="$op $lim"
    if [ -z "$op" ]; then
        echo "meter: FAIL: meter $name has no '<Word> ratchet: $name >= N' line in $doc" >&2
        st=FAIL ok=1 r=none
    elif { [ "$op" = '>=' ] && [ "$val" -lt "$lim" ]; } || { [ "$op" = '<=' ] && [ "$val" -gt "$lim" ]; }; then
        echo "meter: FAIL: $name $val $unit is not $op the ratchet's $lim ($doc): restore it, or change the ratchet there with a reason" >&2
        st=FAIL ok=1
    elif [ "$val" != "$lim" ]; then
        st="ok, can move to $val"
    fi
    printf '%s\t%s %s\t%s\t%s\t%s\n' "$name" "$val" "$unit" "$r" "$st" "$note" >> "$T/mst"
done < "$T/meters"
while read -r name _ _; do
    if ! awk -v n="$name" '$2 == n { f = 1 } END { exit !f }' "$T/meters"; then
        echo "meter: FAIL: $doc has a ratchet for meter $name, but no scripts/meter.d plugin prints it" >&2
        ok=1
    fi
done < "$T/ratchets"
# The summary: one line a meter (name, value, ratchet, status, note)
echo "meters:"
printf '  %-16s %-18s %-12s %s\n' checked "$((share / 10)).$((share % 10))%" ">= $((want / 10)).$((want % 10))%" "$cst"
printf '  %-16s %-18s %-12s %s\n' legacy "$nleg files" "<= $wleg" "$lst"
printf '  %-16s %-18s %-12s %s\n' trusted_table "$(wc -l < "$T/rows") functions" "= doc table" "$tst"
awk -F '\t' '{ printf "  %-16s %-18s %-12s %s%s\n", $1, $2, $3, $4, ($5 != "" ? " (" $5 ")" : "") }' "$T/mst"
[ "$mode" = --check ] || exit 0
[ $ok = 0 ] && echo "meter: ok: every meter at or past its ratchet, trusted table current"
exit $ok

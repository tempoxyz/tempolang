#!/bin/sh
# The claims ledger (docs/CLAIMS.md): one row per claim the project makes,
# from docs/claims.list, with its status (proved, checked, validated,
# tested), what it rests on, a count measured by the row's own command, and
# the command that reproduces it. scripts/audit.sh holds the proved and
# validated rows to their evidence; this script renders and counts.
#
#   scripts/claims.sh                 measure every row, write docs/CLAIMS.md
#   scripts/claims.sh --meter         the ledger's meters, for scripts/meter.d/claims.sh:
#                                     claims_proved (proved rows whose source
#                                     slice still has its sha256), claims_validated
#                                     (functions of docs/claims/tl0tv.tsv validated
#                                     whose definitions and callees are unchanged),
#                                     claims_tcb_lines (lines of the files the
#                                     proved, validated and checked rows trust,
#                                     lean/Tl0/X86.lean aside), claims_x86_model_lines
#                                     (lines of that x86-64 model)
#   scripts/claims.sh --tcb-rise      the trusted base's rise rule, for scripts/meter.d/claims.sh
#                                     and GROUP=core: fails when claims_tcb_lines rose from
#                                     the base commit (CLAIMS_BASE, default HEAD^) to this
#                                     tree while neither claims_validated nor claims_proved
#                                     rose; skips with a note when the base is not in the
#                                     clone (a depth-1 checkout). CLAIMS_BASE_METER and
#                                     CLAIMS_HEAD_METER, files of --meter output, stand in
#                                     for either side's measurement (tests/claims/tcb-rise.sh)
#   scripts/claims.sh --cache halts|meter|lean-diff
#                                     keep a slow tool's output in $CL (target/claims):
#                                     meter.sh --halts, meter.sh, lean-diff.sh 200 1
#   scripts/claims.sh --tl0tv [OUT]   run scripts/tl0tv.sh on word.tl's program (or read
#                                     its output OUT) and write docs/claims/tl0tv.tsv
#   scripts/claims.sh --tl0tv-count   that table's count line
#   scripts/claims.sh --slice FILE FN...
#                                     the sha256 of FN...'s definitions in FILE (in
#                                     file order; a definition runs from its "fn NAME("
#                                     line to the first line that is exactly "}")
#   scripts/claims.sh --closure FN FILE...
#                                     the sha256 of FN's definition and of every
#                                     function it reaches by calls, in the program
#                                     FILE... (sorted by name)
#   scripts/claims.sh --rows          the list's rows, one line each: id status theorem about sha
#
# The compiler is $TL0C (default seed/tlc).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
TL0C=${TL0C:-seed/tlc}
export TL0C
CL=${CL:-$root/target/claims}
export CL
list=${CLAIMS_LIST:-docs/claims.list}
X86M=lean/Tl0/X86.lean
tsv=${CLAIMS_TSV:-docs/claims/tl0tv.tsv}
PROG="src-tl/rt.tl src-tl/exec/word.tl tests/tl0tv/word_main.tl"
mode=${1:-}

# The definitions of the named functions in a file, in file order.
defs() {
    f=$1; shift
    awk -v NAMES="$*" '
    BEGIN { n = split(NAMES, a, " "); for (i = 1; i <= n; i++) want[a[i]] = 1 }
    { if (!on && match($0, /fn [A-Za-z_][A-Za-z0-9_]*\(/)) { nm = substr($0, RSTART + 3, RLENGTH - 4); if (nm in want) on = 1 }
      if (on) { print; if ($0 == "}") on = 0 } }' "$f"
}

# The definition of fn and every function it reaches, sorted by name.
closure() {
    fn=$1; shift
    awk -v ROOT="$fn" '
    { if (!on && match($0, /^[^\/]*fn [A-Za-z_][A-Za-z0-9_]*\(/)) {
          s = substr($0, RSTART, RLENGTH); sub(/.*fn /, "", s); sub(/\($/, "", s); cur = s; on = 1; body[cur] = "" }
      if (on) { body[cur] = body[cur] $0 "\n"; if ($0 == "}") on = 0 } }
    END {
      for (f in body) { t = body[f]; sub(/^[^{]*\{/, "", t)
          while (match(t, /[A-Za-z_][A-Za-z0-9_]*\(/)) { c = substr(t, RSTART, RLENGTH - 1); if (c in body) calls[f, c] = 1; t = substr(t, RSTART + RLENGTH) } }
      if (!(ROOT in body)) exit 1
      seen[ROOT] = 1; q[1] = ROOT; nq = 1
      for (i = 1; i <= nq; i++) for (g in body) if (((q[i], g) in calls) && !(g in seen)) { seen[g] = 1; q[++nq] = g }
      n = 0; for (g in seen) names[++n] = g
      for (i = 2; i <= n; i++) { v = names[i]; j = i - 1; while (j > 0 && names[j] > v) { names[j + 1] = names[j]; j-- } names[j + 1] = v }
      for (i = 1; i <= n; i++) printf "%s", body[names[i]] }' "$@"
}

sha() { sha256sum | cut -c1-64; }

# The rows: each key's value, tab-separated in a fixed order.
KEYS="id claim scope status trusts tcb measure reproduce theorem about copy gen sha"
rows() {
    awk -v keys="$KEYS" '
    BEGIN { nk = split(keys, K, " ") }
    function flush(  s, i) { if (v["id"] != "") { s = ""; for (i = 1; i <= nk; i++) s = s (i > 1 ? "\t" : "") v[K[i]]; print s } split("", v) }
    /^#/ { next }
    /^[[:space:]]*$/ { flush(); next }
    { k = $0; sub(/:.*/, "", k); x = $0; sub(/^[a-z]+:[ ]?/, "", x); v[k] = x }
    END { flush() }' "$list"
}
# fields: 1 id 2 claim 3 scope 4 status 5 trusts 6 tcb 7 measure 8 reproduce 9 theorem 10 about 11 copy 12 gen 13 sha
field() { printf '%s\n' "$1" | cut -f"$2"; }

# The sha256 of a row's about: FILE:FN,FN or FILE:- (the whole file)
about_sha() {
    f=${1%%:*}; fns=${1#*:}
    [ -f "$f" ] || { echo missing; return; }
    if [ "$fns" = - ]; then sha < "$f"; else defs "$f" $(echo "$fns" | tr ',' ' ') | sha; fi
}

prog_hashes() {
    printf '# seed-sha256 %s\n' "$(sha < seed/tlc)"
    printf '# tl0c-sha256 %s (src-tl/tl0c, x86.tl, x86dec.tl, elf.tl, rt.tl, sys.tl)\n' "$(cat $(ls src-tl/tl0c/*.tl | LC_ALL=C sort) src-tl/x86.tl src-tl/x86dec.tl src-tl/elf.tl src-tl/rt.tl src-tl/sys.tl | sha)"
}

case $mode in
--slice) shift; f=$1; shift; defs "$f" "$@" | sha; exit 0 ;;
--about) about_sha "$2"; exit 0 ;;
--closure) shift; fn=$1; shift; closure "$fn" "$@" | sha; exit 0 ;;
--rows) rows | awk -F '\t' '{ printf "%s %s %s %s %s %s %s\n", $1, $4, ($9 == "" ? "-" : $9), ($10 == "" ? "-" : $10), ($13 == "" ? "-" : $13), ($11 == "" ? "-" : $11), ($12 == "" ? "-" : $12) }'; exit 0 ;;
--cache)
    mkdir -p "$CL"
    case ${2:-} in
    halts) sh scripts/meter.sh --halts > "$CL/meter-halts.out" 2>&1 ;;
    meter) sh scripts/meter.sh > "$CL/meter.out" 2>&1 || : ;;
    lean-diff) sh scripts/lean-diff.sh 200 1 > "$CL/lean-diff.out" 2>&1 || : ;;
    *) echo "usage: $0 --cache halts|meter|lean-diff" >&2; exit 2 ;;
    esac
    exit 0 ;;
--tl0tv)
    mkdir -p "$CL" "$(dirname "$tsv")"
    out=${2:-}
    if [ -z "$out" ]; then
        out=$CL/tl0tv.out
        sh scripts/tl0tv.sh w_ $PROG > "$out" 2>&1 || :
    fi
    {
        echo "# tl0tv's results on every function of exec/word.tl (scripts/claims.sh --tl0tv)"
        echo "# program: $PROG"
        prog_hashes
        echo "# fn	result	closure-sha256 (the definition and every callee's: scripts/claims.sh --closure)	tl0tv's line"
        grep '^tl0tv: w_[A-Za-z0-9_]* ' "$out" | while read -r _ fn rest; do
            case $rest in "ok ("*) r=ok ;; FAIL*) r=fail ;; unknown*) r=unknown ;; *) r=oos ;; esac
            printf '%s\t%s\t%s\t%s\n' "$fn" "$r" "$(closure "$fn" $PROG | sha)" "$rest"
        done
    } > "$tsv"
    sh "$0" --tl0tv-count
    exit 0 ;;
--tl0tv-count|--tl0tv-fresh)
    [ -f "$tsv" ] || { if [ "$mode" = --tl0tv-fresh ]; then echo 0; else echo "no $tsv (scripts/claims.sh --tl0tv)"; fi; exit 0; }
    seed_now=$(sha < seed/tlc)
    seed_was=$(sed -n 's/^# seed-sha256 //p' "$tsv")
    n=0; v=0; fresh=0; stale=""
    tmp=$(mktemp "${TMPDIR:-/tmp}/claims.XXXXXX")
    grep -v '^#' "$tsv" > "$tmp" || :
    while IFS='	' read -r fn r h _; do
        n=$((n + 1))
        [ "$r" = ok ] || continue
        v=$((v + 1))
        if [ "$(closure "$fn" $PROG 2> /dev/null | sha)" = "$h" ]; then fresh=$((fresh + 1)); else stale="$stale $fn"; fi
    done < "$tmp"
    rm -f "$tmp"
    if [ "$mode" = --tl0tv-fresh ]; then echo "$fresh"; [ -z "$stale" ] || printf '%s\n' $stale >&2; exit 0; fi
    s=$(echo $stale | wc -w | tr -d ' ')
    seednote="at this seed"
    [ "$seed_now" = "$seed_was" ] || seednote="at seed $(echo "$seed_was" | cut -c1-12), not this one (stale until scripts/claims.sh --tl0tv)"
    echo "$v of $n functions validated, $fresh of them unchanged since ($s source-stale), $seednote"
    exit 0 ;;
--tcb-rise)
    # The base's meters: only what --meter reads (the list, the validated
    # table, the sources, the Lean files, word_main.tl and the seed, ~40 MB)
    # out of the base commit, measured by this tree's claims.sh so both
    # sides count alike.
    base=${CLAIMS_BASE:-HEAD^}
    T=$(mktemp -d "${TMPDIR:-/tmp}/claims-rise.XXXXXX")
    trap 'rm -rf "$T"' EXIT INT TERM
    if [ -n "${CLAIMS_BASE_METER:-}" ]; then
        cp "$CLAIMS_BASE_METER" "$T/base"
    else
        if ! git rev-parse -q --verify "$base^{commit}" > /dev/null 2>&1; then
            echo "claims: tcb-rise: skipped: no base commit $base in this clone (a shallow checkout; CI fetches depth 2)"
            exit 0
        fi
        mkdir -p "$T/b/scripts"
        paths=""
        for q in docs/claims.list docs/claims src-tl lean tests/tl0tv seed; do
            if git cat-file -e "$base:$q" 2> /dev/null; then paths="$paths $q"; fi
        done
        [ -n "$paths" ] || { echo "claims: tcb-rise: skipped: $base has no claims ledger"; exit 0; }
        # shellcheck disable=SC2086
        git archive "$base" $paths | tar -x -C "$T/b"
        cp scripts/claims.sh "$T/b/scripts/claims.sh"
        env -u CLAIMS_LIST -u CLAIMS_TSV CL="$T/cl" sh "$T/b/scripts/claims.sh" --meter > "$T/base"
    fi
    if [ -n "${CLAIMS_HEAD_METER:-}" ]; then cp "$CLAIMS_HEAD_METER" "$T/head"; else sh "$0" --meter > "$T/head"; fi
    mval() { sed -n "s/^meter $1 \([0-9]*\) .*/\1/p" "$2" | head -n 1; }
    bt=$(mval claims_tcb_lines "$T/base"); ht=$(mval claims_tcb_lines "$T/head")
    bv=$(mval claims_validated "$T/base"); hv=$(mval claims_validated "$T/head")
    bp=$(mval claims_proved "$T/base"); hp=$(mval claims_proved "$T/head")
    for x in "$bt" "$ht" "$bv" "$hv" "$bp" "$hp"; do
        [ -n "$x" ] || { echo "claims: tcb-rise: FAIL: a side printed no claims_tcb_lines, claims_validated or claims_proved meter" >&2; exit 1; }
    done
    what="claims_tcb_lines $bt -> $ht, claims_validated $bv -> $hv, claims_proved $bp -> $hp, against ${CLAIMS_BASE_METER:+a given meter}${CLAIMS_BASE_METER:-$base}"
    if [ "$ht" -gt "$bt" ] && [ "$hv" -le "$bv" ] && [ "$hp" -le "$bp" ]; then
        echo "claims: tcb-rise: FAIL: the trusted base rose while neither validated nor proved claims did ($what): trust new lines only in the commit that buys a claim with them" >&2
        exit 1
    fi
    echo "claims: tcb-rise: ok ($what)"
    exit 0 ;;
--meter)
    tmp=$(mktemp "${TMPDIR:-/tmp}/claims.XXXXXX")
    rows > "$tmp"
    p=0
    while IFS= read -r l; do
        [ "$(field "$l" 4)" = proved ] || continue
        a=$(field "$l" 10); want=$(field "$l" 13)
        if [ -n "$a" ] && [ "$(about_sha "$a")" = "$want" ]; then p=$((p + 1)); fi
    done < "$tmp"
    v=$(sh "$0" --tl0tv-fresh 2> /dev/null || echo 0)
    files=$(awk -F '\t' '$4 == "proved" || $4 == "validated" || $4 == "checked" { print $6 }' "$tmp" | tr ' ' '\n' | grep . | LC_ALL=C sort -u)
    rm -f "$tmp"
    # the x86-64 model (lean/Tl0/X86.lean) is its own meter: it grows with the
    # instruction forms the proofs need; every other trusted file only shrinks
    t=0; x=0
    for f in $files; do
        [ -f "$f" ] || continue
        if [ "$f" = "$X86M" ]; then x=$(wc -l < "$f"); else t=$((t + $(wc -l < "$f"))); fi
    done
    echo "claims: $p proved rows bound to their source, $v functions validated and unchanged, trusted base $t lines and the x86-64 model's $x"
    echo "meter claims_proved $p rows proved (kernel-checked Lean bound to its source by sha256; scripts/audit.sh checks the proofs)"
    echo "meter claims_validated $v functions translation-validated whose source and callees are unchanged (docs/claims/tl0tv.tsv)"
    echo "meter claims_tcb_lines $t lines of the files the proved, validated and checked claims trust, the x86-64 model aside"
    echo "meter claims_x86_model_lines $x lines of the x86-64 model the machine-code proofs trust ($X86M)"
    exit 0 ;;
"") ;;
*) echo "usage: see the header of $0" >&2; exit 2 ;;
esac

# ---- render docs/CLAIMS.md ----
mkdir -p "$CL"
T=$(mktemp -d "${TMPDIR:-/tmp}/claims.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
rows > "$T/rows"
head=$(git rev-parse --short=10 HEAD 2> /dev/null || echo "-")
{
echo "# Claims"
echo
echo "Generated by scripts/claims.sh from docs/claims.list on $head, $(date -u +%Y-%m-%d). Do not edit: change the"
echo "list and run the script. Status: **proved** is kernel-checked Lean that scripts/audit.sh passes (no sorry, no"
echo "native_decide or bv_decide, no axiom beyond propext, Quot.sound and Classical.choice, a statement that names the"
echo "code it is about, and that code still has the sha256 the row records); **checked** is discharged by tempolang's"
echo "own checker; **validated** is tl0tv's per-function translation validation; **tested** is DST, oracle, fuzz,"
echo "replay or vectors; **assumed** is an annotation kind the checker takes on trust, with its count. Each count is"
echo "the output of the row's measure command in docs/claims.list."
echo
echo "| claim | scope | status | rests on | count | reproduce |"
echo "|---|---|---|---|---|---|"
while IFS= read -r l; do
    st=$(field "$l" 4)
    m=$(field "$l" 7)
    c=$( (sh -c "$m") 2> /dev/null | head -n 1 || :)
    [ -n "$c" ] || c="not measured here"
    case $st in
    proved) a=$(field "$l" 10); want=$(field "$l" 13)
        if [ "$(about_sha "$a")" = "$want" ]; then c="BT$(field "$l" 9)BT; $c"; else c="STALE: $a changed since the proof ($c)"; fi ;;
    esac
    printf '| %s | %s | **%s** | %s | %s | BT%sBT |\n' "$(field "$l" 2)" "$(field "$l" 3)" "$st" "$(field "$l" 5)" "$c" "$(field "$l" 8)"
done < "$T/rows" | sed 's/BT/\x60/g'
echo
echo "## By status"
echo
echo "| status | claims |"
echo "|---|---|"
for s in proved checked validated tested assumed; do printf '| %s | %s |\n' "$s" "$(awk -F '\t' -v s="$s" '$4 == s' "$T/rows" | wc -l | tr -d ' ')"; done
echo
echo "## Validated functions"
echo
echo "$(sh "$0" --tl0tv-count). docs/claims/tl0tv.tsv lists them; scripts/audit.sh refuses the table when a validated"
echo "function, one of its callees or the seed changed since tl0tv's run."
echo
echo "## The ratchet"
echo
sh "$0" --meter | sed -n 's/^meter \([a-z_]*\) \([0-9]*\) \(.*\)/- \1 = \2: \3/p'
echo
echo "docs/ARCHITECTURE.md's \"Claims ratchet\" lines hold them (scripts/meter.d/claims.sh, scripts/meter.sh --check):"
echo "proved and validated only go up, the trusted base's lines only go down; the x86-64 model's lines rise only with"
echo "claims_proved, once scripts/x86-diff.sh has run each form it adds on the processor against the model."
echo
echo "## What stays trusted"
echo
echo "- seed/tlc (sha256 $(cut -c1-16 seed/SHA256)...): the compiler every build and every checker run starts from; the"
echo "  seed fixpoint shows only that it and src-tl agree."
echo "- tempolang's checker for every **checked** row, and the contracts of @trusted functions and intrinsics it assumes"
echo "  ($(sh scripts/meter.sh --rows 2> /dev/null | wc -l | tr -d ' ') @trusted functions: scripts/meter.sh --rows)."
echo "- tl0tv's statement of tl0 and of x86 (src-tl/tl0tv) for every **validated** row."
echo "- For **proved** rows: the Lean kernel, tl0's Lean semantics (fuzzed against native code, not derived from tl0c),"
echo "  and for machine code the x86-64 model and decoder of lean/Tl0/X86.lean and the processor."
} > "$T/CLAIMS.md"
mv "$T/CLAIMS.md" docs/CLAIMS.md
echo "claims: wrote docs/CLAIMS.md ($(wc -l < "$T/rows" | tr -d ' ') claims)"

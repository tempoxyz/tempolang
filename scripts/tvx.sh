#!/bin/sh
# Translation validation of tl0c's x86-64 code (src-tl/tvx.tl): for every
# function of a program, that the machine code tl0c emitted computes what
# the function's tl0 body computes (its return value, its stores, its calls
# and syscalls in order, its traps), path by path. Builds tvx and the
# current compiler (tlc from src-tl/tlc.files, built by TL0C), then
#   1. validates every function of the validator build
#      (scripts/node-devnet/build-validator.sh, built by that compiler),
#      or of ELF (SYMS its "tlc build0 syms", SOURCE what tl0c read), or
#      of the one-file program PROGRAM built by that compiler, when given;
#      then every program of tests/tl0 tl0c builds;
#   2. refutes planted tl0c edits (TVX_MUTANTS=0 skips them): tlc built
#      from an edited src-tl/tl0c/gen.tl or src-tl/x86.tl compiles tlc
#      itself, and tvx must reject some function whose code the edit
#      changed (it validates only those, against the unedited build).
# Prints one line per function that disagrees and
#   tvx: N/M functions of the validator build translation-validated (L
#   loop-free, K with loops; U unvalidated by reason: ...)
# then "tvx mutants refuted k/n". Exits 1 on any disagreement, a mutant
# that survives or a build that fails.
#
#   TL0C=path JOBS=n scripts/tvx.sh [ELF SYMS SOURCE | PROGRAM]
set -u
cd "$(dirname "$0")/.."
TL0C="${TL0C:-seed/tlc}"
OUT="${TL_TVX_OUT:-target/tvx}"
JOBS="${JOBS:-2}"
S=src-tl
mkdir -p "$OUT"
# tl0c's files (scripts/test.sh's tl0c list but its main), sys.tl, tvx
# (read from src-tl/tlc.files, so a new tl0c pass joins without an edit here)
TL0C_FILES=$(grep -E '^(rt\.tl|x86\.tl|elf\.tl|x86dec\.tl|tl0c/[a-z0-9_]+\.tl)$' src-tl/tlc.files | grep -v '^tl0c/main\.tl$' | tr '\n' ' ')
TVX_FILES=""
for f in $(echo "$TL0C_FILES" | sed 's/^rt.tl /rt.tl sys.tl /') tvx.tl drivers/tvx.tl; do TVX_FILES="$TVX_FILES $S/$f"; done
bad=0
# build NAME COMPILER FILE...: FILE... concatenated (each and a 0x1c) into $OUT/NAME.
build() {
    name=$1; cc=$2; shift 2
    for f in "$@"; do cat "$f"; printf '\n\034'; done | "$cc" build0 > "$OUT/$name.tmp" 2> "$OUT/$name.err" ||
        { echo "FAIL build $name: $(head -c 300 "$OUT/$name.err")"; return 1; }
    chmod +x "$OUT/$name.tmp" && mv "$OUT/$name.tmp" "$OUT/$name"
}
# merge LABEL REPORT...: the shards' FAIL lines and their summaries added up
merge() {
    label=$1; shift
    grep -h '^tvx: FAIL' "$@"
    awk -v label="$label" '
      /^tvx: [0-9]+\/[0-9]+ functions of / {
        s = $0; sub(/^tvx: /, "", s); split(s, a, "/"); n += a[1]; m += a[2] + 0
        t = substr(s, index(s, "(") + 1); lf += t + 0
        t = substr(t, index(t, ", ") + 2); lp += t + 0
        t = substr(t, index(t, "; ") + 2); u += t + 0
        r = substr(t, index(t, "reason:") + 7); sub(/\)$/, "", r)
        k = split(r, xs, ",")
        for (i = 1; i <= k; i++) { x = xs[i]; sub(/^ */, "", x); if (x == "") continue
          c = x; sub(/.* /, "", c); w = x; sub(/ [0-9]+$/, "", w)
          if (!(w in cnt)) order[++no] = w
          cnt[w] += c }
        next }
      /^tvx: [0-9]+ paths, [0-9]+ failed/ { s = $0; sub(/^tvx: /, "", s); p += s + 0; t = substr(s, index(s, ", ") + 2); f += t + 0 }
      END {
        line = ""
        for (i = 1; i <= no; i++) line = line (i > 1 ? "," : "") " " order[i] " " cnt[order[i]]
        printf "tvx: %d/%d functions of %s translation-validated (%d loop-free, %d with loops; %d unvalidated by reason:%s)\n", n, m, label, lf, lp, u, line
        printf "tvx: %d paths, %d failed\n", p, f
      }' "$@"
}
# tlc's sources, from DIR (default src-tl)
tlc_files() { for f in $(cat "$S/tlc.files"); do echo "${1:-$S}/$f"; done; }
# --t0 FILE: one program of tests/tl0 with the tvx and tlc built here (a
# program tl0c rejects, an error test, has no report)
if [ "${1:-}" = --t0 ]; then
    b=$OUT/tl0/$(basename "$2" .tl)
    { cat "$2"; printf '\n\034'; } > "$b.src"
    if "$OUT/tlc" build0 < "$b.src" > "$b.elf" 2> /dev/null && "$OUT/tlc" build0 syms < "$b.src" > "$b.syms" 2> /dev/null; then
        "$OUT/tvx" "$b.elf" "$b.syms" "$2" < "$b.src" > "$b.out" 2>&1
    fi
    rm -f "$b.src" "$b.elf" "$b.syms"
    exit 0
fi
# shellcheck disable=SC2086
build tvx "$TL0C" $TVX_FILES || exit 1
# shellcheck disable=SC2046
build tlc "$TL0C" $(tlc_files) || exit 1
TLC="$OUT/tlc"

t0=$(date +%s)
if [ $# = 1 ]; then
    # one program: built (and its syms) by the current compiler
    { cat "$1"; printf '\n\034'; } > "$OUT/one.src"
    "$TLC" build0 < "$OUT/one.src" > "$OUT/one" 2> "$OUT/one.err" && "$TLC" build0 syms < "$OUT/one.src" > "$OUT/one.syms" 2>> "$OUT/one.err" ||
        { echo "FAIL build $1: $(head -c 300 "$OUT/one.err")"; exit 1; }
    "$OUT/tvx" "$OUT/one" "$OUT/one.syms" "$1" < "$OUT/one.src" > "$OUT/report" 2>&1; code=$?
elif [ $# = 3 ]; then
    "$OUT/tvx" "$1" "$2" "$(basename "$1")" < "$3" > "$OUT/report" 2>&1; code=$?
else
    STATE_FILES=full TL_SYMS=1 KEEP_SRC="$OUT/val.kept" sh scripts/node-devnet/build-validator.sh "$TLC" "$OUT/val" > "$OUT/val.err" 2>&1 ||
        { echo "FAIL build the validator: $(tail -c 300 "$OUT/val.err")"; exit 1; }
    # the source tlc build0 read: whole-line comments emptied
    sed 's|^[[:space:]]*//.*$||' "$OUT/val.kept" > "$OUT/val.src"
    t0=$(date +%s)
    # JOBS shards at once (the functions whose index is k mod JOBS), merged
    k=0
    while [ $k -lt "$JOBS" ]; do
        "$OUT/tvx" "$OUT/val" "$OUT/val.syms" "the validator build" "%$k/$JOBS" < "$OUT/val.src" > "$OUT/report.$k" 2>&1 &
        k=$((k + 1))
    done
    wait
    code=0
    k=0
    while [ $k -lt "$JOBS" ]; do
        grep -q '^tvx: [0-9]* paths, 0 failed' "$OUT/report.$k" || code=1
        k=$((k + 1))
    done
    merge "the validator build" "$OUT"/report.[0-9]* > "$OUT/report"
fi
grep '^tvx: FAIL' "$OUT/report"
line=$(grep '^tvx: [0-9]*/' "$OUT/report" | head -n 1)
[ -n "$line" ] || { echo "FAIL tvx: $(tail -n 3 "$OUT/report" | tr '\n' ' ')"; exit 1; }
echo "$line"
[ $code = 0 ] || bad=1
# The ratchet (docs/ARCHITECTURE.md "tvx ratchet (scripts/tvx.sh, not meter.sh): validated >= N
# functions of the validator build"): the validated count may only grow;
# a code generation change that tvx cannot follow fails here until tvx
# learns it, or the ratchet is lowered there with a reason.
if [ $# = 0 ]; then
    tvn=$(echo "$line" | sed -n 's/^tvx: \([0-9]*\)\/.*/\1/p')
    tvw=$(sed -n "s/^tvx ratchet (scripts\/tvx.sh, not meter.sh): validated >= \([0-9]*\) .*/\1/p" docs/ARCHITECTURE.md | head -1)
    if [ -z "$tvw" ]; then
        echo "FAIL tvx: no 'tvx ratchet (scripts/tvx.sh, not meter.sh): validated >= N' line in docs/ARCHITECTURE.md"; bad=1
    elif [ "$tvn" -lt "$tvw" ]; then
        echo "FAIL tvx: $tvn functions validated, below the ratchet's $tvw (docs/ARCHITECTURE.md)"; bad=1
    else
        echo "tvx: ratchet ok: $tvn >= $tvw"
    fi
fi
echo "tvx: $(sed -n 's/^tvx: \([0-9]* paths.*\)/\1/p' "$OUT/report"), $(( $(date +%s) - t0 ))s"
[ $# != 0 ] && exit $bad

# every program of tests/tl0 tl0c builds (inlining, layout, traps, the
# checker's proven sites: the shapes the validator may not have)
t1=$(date +%s)
rm -rf "$OUT/tl0"; mkdir -p "$OUT/tl0"
ls tests/tl0/*.tl | xargs -P "$JOBS" -n 1 sh "$0" --t0
np=$(ls "$OUT"/tl0/*.out 2> /dev/null | wc -l | tr -d ' ')
merge "tests/tl0's $np programs" "$OUT"/tl0/*.out > "$OUT/report.tl0"
grep '^tvx: FAIL' "$OUT/report.tl0"
grep '^tvx: [0-9]*/' "$OUT/report.tl0"
grep -q '^tvx: [0-9]* paths, 0 failed' "$OUT/report.tl0" || bad=1
echo "tvx: tests/tl0 $(sed -n 's/^tvx: \([0-9]* paths.*\)/\1/p' "$OUT/report.tl0"), $(( $(date +%s) - t1 ))s"
[ "${TVX_MUTANTS:-1}" = 0 ] && exit $bad

# ---- planted tl0c edits ----
# The program they compile: tlc itself, built by the unedited compiler
# (its syms and source too), the base the edited builds are compared with.
# shellcheck disable=SC2046
for f in $(tlc_files); do cat "$f"; printf '\n\034'; done > "$OUT/p.src"
"$TLC" build0 < "$OUT/p.src" > "$OUT/p.elf" 2> "$OUT/p.err" && "$TLC" build0 syms < "$OUT/p.src" > "$OUT/p.syms" 2>> "$OUT/p.err" ||
    { echo "FAIL build the base program: $(head -c 300 "$OUT/p.err")"; exit 1; }
# mut NAME FILE PERL: tlc from src-tl with FILE edited by perl -0pe PERL
# compiles the program; tvx must reject a function the edit changed.
mut() {
    d=$OUT/m.$1; rm -rf "$d"; mkdir -p "$d/src"
    cp -r "$S/." "$d/src"
    perl -0pe "$3" "$S/$2" > "$d/src/$2"
    if cmp -s "$S/$2" "$d/src/$2"; then echo "FAIL mutant $1: the edit did not apply"; return 1; fi
    # shellcheck disable=SC2046
    for f in $(tlc_files "$d/src"); do cat "$f"; printf '\n\034'; done | "$TLC" build0 > "$d/tlc" 2> "$d/err" ||
        { echo "FAIL mutant $1: build: $(head -c 200 "$d/err")"; return 1; }
    chmod +x "$d/tlc"
    "$d/tlc" build0 < "$OUT/p.src" > "$d/p.elf" 2> "$d/err" && "$d/tlc" build0 syms < "$OUT/p.src" > "$d/p.syms" 2>> "$d/err" ||
        { echo "FAIL mutant $1: it rejects the program: $(head -c 200 "$d/err")"; return 1; }
    "$OUT/tvx" "$d/p.elf" "$d/p.syms" "mutant $1" "$OUT/p.elf" "$OUT/p.syms" < "$OUT/p.src" > "$d/out" 2>&1
    c=$?
    f=$(grep -m 1 '^tvx: FAIL' "$d/out" | sed 's/^tvx: FAIL //')
    if [ $c = 1 ] && [ -n "$f" ]; then
        echo "refuted $1: $f"
    else
        echo "FAIL mutant $1 survives: exit $c, $(grep '^tvx: [0-9]*/' "$d/out")"
        return 1
    fi
    rm -rf "$d"
}
# NAME FILE PERL, tab-separated (FILE under src-tl)
cat > "$OUT/mutants" <<'EOF'
if-jump-flipped	tl0c/gen.tl	s/        asm_jcc\(t0_cc \^ 1, l\);/        asm_jcc(t0_cc, l);/
sub-operands-swapped	x86.tl	s/(fn asm_sub_rax_rcx\(\) -> u64 \{\n    asm_b3\(0x48, 0x29, )0xc8\)/${1}0xc1)/
cmp-imm-off-by-one	tl0c/gen.tl	s/(        t0_loc_rmi\(0x81, 7, d\);\n        asm_u32\()v\)/$1v + 1)/
pow2-mask-off-by-one	tl0c/gen.tl	s/    let m = \(1 << k\) - 1;\n    if k < 32 \{/    let m = 1 << k;\n    if k < 32 {/
u64-store-dropped	tl0c/gen.tl	s/(    if tk == TYK_U64 \{\n)        t0_ea_emit\(1, 0x89, 0, vr, b, ix, sc, disp\);\n/$1/
shl-count-off-by-one	tl0c/gen.tl	s/(    \/\/ shl rax, k\n    asm_b3\(0x48, 0xc1, 0xe0\);\n    asm_byte\()k\)/$1k + 1)/
EOF
k=0; n=0
tab=$(printf '\t')
# JOBS at once (each builds tlc and the program)
while IFS="$tab" read -r name file edit; do
    [ -n "$name" ] || continue
    n=$((n + 1))
    { mut "$name" "$file" "$edit" > "$OUT/mut.$name.res" 2>&1; } &
    if [ $((n % JOBS)) = 0 ]; then wait; fi
done < "$OUT/mutants"
wait
while IFS="$tab" read -r name file edit; do
    [ -n "$name" ] || continue
    cat "$OUT/mut.$name.res"
    if grep -q '^refuted' "$OUT/mut.$name.res"; then k=$((k + 1)); else bad=1; fi
done < "$OUT/mutants"
echo "tvx mutants refuted $k/$n"
exit $bad

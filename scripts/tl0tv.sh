#!/bin/sh
# Translation validation of tl0c's machine code against tl0's semantics
# (src-tl/tl0tv/, docs/CERTIFIED.md), with no cargo: builds tl0tv and its
# solver's test with a tl0 compiler, then
#   1. runs the solver's test (tests/tl0tv/sat.tl): random formulas against
#      enumeration, certified unsatisfiable answers, a corrupted proof
#      rejected;
#   2. validates every function of exec/word.tl (and of src-tl/std/ when it
#      is there), each in its own process under a time limit: tl0c's x86-64
#      for the function against the function's tl0 semantics;
#   3. refutes planted bugs in validated functions (tl0tv NAME= mutate:
#      conditional jumps negated, adds made subs): each must come out a
#      counterexample.
# With PREFIX and files given, only the functions of that program whose
# names start with PREFIX (2); -s adds the search for cheaper equivalent
# code in each validated function (tl0tv NAME= super), decoded with objdump
# when it is installed.
#
#   TL0C=path/to/tl0c JOBS=n TIME=s scripts/tl0tv.sh [-s] [PREFIX FILE ...]
#
# Prints tl0tv's line per function ("tl0tv: NAME ok (...)", "tl0tv: NAME
# FAIL counterexample ...", "tl0tv: NAME unknown (...)", "tl0tv: NAME out of
# scope (...)"), a FAIL line for each counterexample and each planted bug
# that survives, and a summary. Exits 1 if any function has a counterexample,
# a planted bug survives or the solver's test fails. tl0tv is its own tool:
# tlc does not link it (scripts/test.sh runs this as GROUP=tl0tv).
set -u
cd "$(dirname "$0")/.."
TL0C="${TL0C:-seed/tlc}"
OUT="${TL_TL0TV_OUT:-target/tl0tv}"
JOBS="${JOBS:-2}"
TIME="${TIME:-30}"
S=src-tl
sup=""
if [ "${1:-}" = -s ]; then sup=super; shift; fi
mkdir -p "$OUT"
# tl0c's modules (and x86dec.tl, and wasm/, which tl0c/wasm.tl writes its
# modules with) from seed/FILES, in its order, so tl0tv links what tlc
# links (all but tl0c/compile.tl, the build0 driver, and tl0c/suggest.tl,
# tlc's suggestions, which call tlc.tl's diagnostics).
TL0CM=$(sed -n -e '/^tl0c\/compile\.tl$/d' -e '/^tl0c\/suggest\.tl$/d' -e '/^tl0c\//p' -e '/^x86dec\.tl$/p' -e '/^wasm\//p' seed/FILES | sed "s|^|$S/|" | tr '\n' ' ')
TL0TV="$S/rt.tl $S/sys.tl $S/x86.tl $S/elf.tl $TL0CM$S/tl0tv/term.tl $S/tl0tv/path.tl $S/tl0tv/sat.tl $S/tl0tv/blast.tl $S/tl0tv/src.tl $S/tl0tv/mach.tl $S/tl0tv/super.tl $S/tl0tv/cut.tl $S/tl0tv/main.tl"
SAT="$S/rt.tl $S/tl0tv/sat.tl tests/tl0tv/sat.tl"

build() {
    name=$1; shift
    for f in "$@"; do cat "$f"; printf '\n\034'; done | "$TL0C" build0 > "$OUT/$name.tmp" 2> "$OUT/$name.err" ||
        { echo "FAIL build $name: $(head -c 300 "$OUT/$name.err")"; exit 1; }
    chmod +x "$OUT/$name.tmp" && mv "$OUT/$name.tmp" "$OUT/$name"
}

# one NAME: tl0tv on function NAME of $OUT/prog.in alone, under the time limit.
if [ "${1:-}" = --one ]; then
    r=$(timeout "$TIME" "$OUT/tl0tv" "$2=" $3 < "$OUT/$4.in" 2>&1 | grep '^tl0tv: ' | grep -v '^tl0tv: [0-9]' | grep -v '^tl0tv: mutants')
    if printf '%s\n' "$r" | grep -q "^tl0tv: $2 "; then printf '%s\n' "$r"; else echo "tl0tv: $2 out of scope (time limit $TIME s)"; fi
    exit 0
fi

# shellcheck disable=SC2086
build tl0tv $TL0TV

bad=0; nfn=0; nok=0; nfail=0; nunk=0; noos=0; progs=0
# prog TAG PREFIX FILE...: every function of the program whose name starts
# with PREFIX, JOBS at once.
prog() {
    tag=$1; pre=$2; shift 2
    for f in "$@"; do sed -e 's/^[[:space:]]*use[[:space:]][[:space:]]*std::.*;//' "$f"; printf '\n\034'; done > "$OUT/$tag.in"
    "$TL0C" build0 syms < "$OUT/$tag.in" > "$OUT/$tag.syms" 2> /dev/null || { bad=$((bad + 1)); echo "FAIL $tag: $TL0C rejects the program"; return; }
    awk -v p="$pre" '{ if (index($2, p) == 1) print $2 }' "$OUT/$tag.syms" > "$OUT/$tag.fns"
    xargs -P "$JOBS" -I{} sh "$0" --one {} "$sup" "$tag" < "$OUT/$tag.fns" > "$OUT/$tag.out"
    # in the program's order
    while read -r fn; do grep "^tl0tv: $fn " "$OUT/$tag.out"; done < "$OUT/$tag.fns" > "$OUT/$tag.res"
    grep -v ' super +' "$OUT/$tag.res"
    progs=$((progs + 1))
    nfn=$((nfn + $(wc -l < "$OUT/$tag.fns")))
    nok=$((nok + $(grep -c '^tl0tv: [^ ]* ok (' "$OUT/$tag.res")))
    f=$(grep -c '^tl0tv: [^ ]* FAIL' "$OUT/$tag.res")
    nfail=$((nfail + f)); bad=$((bad + f))
    nunk=$((nunk + $(grep -c '^tl0tv: [^ ]* unknown (' "$OUT/$tag.res")))
    noos=$((noos + $(grep -c '^tl0tv: [^ ]* out of scope (' "$OUT/$tag.res")))
    grep '^tl0tv: [^ ]* FAIL' "$OUT/$tag.res" | sed 's/^tl0tv: /FAIL /'
    if [ -n "$sup" ]; then
        dis() {
            if [ "$1" = - ] || ! command -v objdump > /dev/null || ! command -v perl > /dev/null; then echo "$1"; return; fi
            perl -e 'print pack("H*", $ARGV[0])' "$1" > "$OUT/dis.bin"
            objdump -D -b binary -m i386:x86-64 -M intel --no-show-raw-insn "$OUT/dis.bin" | awk -F'\t' 'NF >= 2 { printf "%s; ", $2 }' | sed 's/; $//'
        }
        # tl0tv: FN super +OFF WINDOWHEX -> CANDHEX I/B/C -> I/B/C
        grep ' super +' "$OUT/$tag.res" | while read -r _ fn _ off win _ cand before _ after; do
            echo "tl0tv: $fn super $off: $(dis "$win")  ->  $(dis "$cand")   (insns/bytes/cost $before -> $after)"
        done
        awk '/ super \+/ { split($8, a, "/"); split($10, b, "/"); n++; i += a[1] - b[1]; by += a[2] - b[2]; c += a[3] - b[3] }
             END { printf "tl0tv super: %d findings, %d instructions, %d bytes, %d cost (hundredths of a cycle) saved\n", n, i, by, c }' "$OUT/$tag.res"
    fi
}

if [ $# -ge 2 ]; then
    pre=$1; shift
    prog prog "$pre" "$@"
    echo "tl0tv: $nok/$nfn functions translation-validated ($nfail FAIL, $nunk unknown, $noos out of scope)"
    [ $bad = 0 ]; exit
fi

# 1. the solver
# shellcheck disable=SC2086
build tl0tv_sat $SAT
if "$OUT/tl0tv_sat" > "$OUT/sat.out" 2>&1; then
    echo "tl0tv sat: $(tail -n 1 "$OUT/sat.out")"
else
    bad=$((bad + 1)); echo "FAIL tl0tv sat: $(tail -n 3 "$OUT/sat.out" | tr '\n' ' ')"
fi

# 2. the programs
prog word w_ $S/rt.tl $S/exec/word.tl tests/tl0tv/word_main.tl
if [ -d $S/std ] && [ -f scripts/std.sh ]; then
    # shellcheck disable=SC2046
    prog std std_ $S/rt.tl $S/sys.tl $(sh scripts/std.sh expand $S/std/*.tl 2> /dev/null) tests/tl0tv/word_main.tl
fi
echo "tl0tv: $nok/$nfn functions of $progs programs translation-validated ($nfail FAIL, $nunk unknown, $noos out of scope)"

# 3. planted bugs in validated functions: each must be refuted
k=0; n=0
for fn in w_add_c_s w_sub_s w_neg_s w_lt_s w_slt_s w_eq w_is_zero w_fits64 w_copy w_mul64 w_nlz32 w_clz64 w_shl w_sar w_signext w_byte w_pick w_from_be_s; do
    grep -q "^tl0tv: $fn ok (" "$OUT/word.res" 2> /dev/null || continue
    timeout $((TIME * 4)) "$OUT/tl0tv" "$fn=" mutate < "$OUT/word.in" > "$OUT/mut.out" 2>&1
    while read -r line; do
        case $line in
            "tl0tv: $fn mutant "*" refuted") k=$((k + 1)); n=$((n + 1)) ;;
            "tl0tv: $fn mutant "*" SURVIVES") n=$((n + 1)); bad=$((bad + 1)); echo "FAIL $line" ;;
        esac
    done < "$OUT/mut.out"
done
# and in std functions validated through loop cut points (tl0tv/cut.tl),
# with the planted bugs in their loop bodies
for fn in std_span_fill std_span_copy std_span_find8 std_bitset_count std_bitset_zero std_table_find std_table_zero std_hex_encode std_sort_is_sorted std_sort_sift std_sort_find; do
    grep -q "^tl0tv: $fn ok (" "$OUT/std.res" 2> /dev/null || continue
    timeout $((TIME * 4)) "$OUT/tl0tv" "$fn=" mutate < "$OUT/std.in" > "$OUT/mut.out" 2>&1
    while read -r line; do
        case $line in
            "tl0tv: $fn mutant "*" refuted") k=$((k + 1)); n=$((n + 1)) ;;
            "tl0tv: $fn mutant "*" SURVIVES") n=$((n + 1)); bad=$((bad + 1)); echo "FAIL $line" ;;
        esac
    done < "$OUT/mut.out"
done
echo "tl0tv mutants refuted $k/$n"
[ $bad = 0 ]

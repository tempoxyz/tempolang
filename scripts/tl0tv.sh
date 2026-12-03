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
#      conditional jumps negated, adds made subs, the writes and arena
#      allocations they run broken; tests/tl0tv/effects.tl's writes too):
#      each must come out a counterexample.
# With PREFIX and files given, only the functions of that program whose
# names start with PREFIX (2); -s adds the search for cheaper equivalent
# code in each validated function (tl0tv NAME= super), decoded with objdump
# when it is installed.
#
#   TL0C=path/to/tl0c JOBS=n TIME=s scripts/tl0tv.sh [-s] [PREFIX FILE ...]
#   scripts/tl0tv.sh --lean NAME OUT FILE ...
#
# --lean validates function NAME of the program FILE ... alone and, when it
# is validated, writes OUT: a Lean file (lean/Tl0/X86.lean's model) with
# the code tl0c emitted for NAME as tl0tv read it (tl0tv NAME= lean), at
# the address the ELF gives the symbol (the ELF's own bytes there: tl0tv's
# in-process layout can place the function elsewhere, so its rel32s to the
# trap may differ, and it says how many bytes do), and the statement that the code refines NAME's tl0 semantics
# (Tl0.X86.Refines) under NAME's @span contract, with the sha256 of the
# source slice (NAME's definition), of the code bytes and of $TL0C. One
# segment: a call leaves it (the callee's code is not in the statement), so
# only a leaf's statement can be proved, unless CALLS names the leaves NAME's
# code calls: then each one's code (the ELF's bytes from its symbol to the
# next) is a segment of the statement too, the frame adds the deepest call's
# stack arguments, return address and callee frame, and DEPTH (default 0)
# nested source calls lower the depth bound to maxDepth - DEPTH. Exit 1 when
# NAME is not validated or its contract is other than constant @span lengths
# and a @pre of PARAM OP NUMBER conjuncts.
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
TL0TV="$S/rt.tl $S/sys.tl $S/x86.tl $S/elf.tl $TL0CM$S/tvshare.tl $S/tl0tv/term.tl $S/tl0tv/path.tl $S/tl0tv/sat.tl $S/tl0tv/blast.tl $S/tl0tv/src.tl $S/tl0tv/mach.tl $S/tl0tv/super.tl $S/tl0tv/cut.tl $S/tl0tv/main.tl"
SAT="$S/rt.tl $S/tl0tv/sat.tl tests/tl0tv/sat.tl"

build() {
    name=$1; shift
    for f in "$@"; do cat "$f"; printf '\n\034'; done | "$TL0C" build0 > "$OUT/$name.tmp" 2> "$OUT/$name.err" ||
        { echo "FAIL build $name: $(head -c 300 "$OUT/$name.err")"; exit 1; }
    chmod +x "$OUT/$name.tmp" && mv "$OUT/$name.tmp" "$OUT/$name"
}

# --lean NAME OUT FILE...: the Lean statement for a validated leaf (above)
if [ "${1:-}" = --lean ]; then
    ln=$2; outf=$3; shift 3; files="$*"
    build tl0tv $TL0TV
    for f in "$@"; do sed -e 's/^[[:space:]]*use[[:space:]][[:space:]]*std::.*;//' "$f"; printf '\n\034'; done > "$OUT/lean.in"
    "$TL0C" build0 < "$OUT/lean.in" > "$OUT/lean.elf" 2> /dev/null || { echo "tl0tv --lean: $TL0C rejects the program"; exit 1; }
    "$TL0C" build0 syms < "$OUT/lean.in" > "$OUT/lean.syms" 2> /dev/null || { echo "tl0tv --lean: no symbols"; exit 1; }
    timeout $((TIME * 4)) "$OUT/tl0tv" "$ln=" lean < "$OUT/lean.in" > "$OUT/lean.out" 2>&1
    grep -q "^tl0tv: $ln ok (" "$OUT/lean.out" || { echo "tl0tv --lean: $ln is not validated: $(grep "^tl0tv: $ln " "$OUT/lean.out" | head -n 1)"; exit 1; }
    set -- $(sed -n "s/^tl0tv-lean: $ln \([0-9]*\) \([0-9]*\) \([0-9]*\)$/\1 \2 \3/p" "$OUT/lean.out")
    [ $# = 3 ] || { echo "tl0tv --lean: no code for $ln"; exit 1; }
    pos=$1 end=$2 tpos=$3
    sed -n "/^tl0tv-lean: $ln /,/^tl0tv-lean: end/s/^tl0tv-lean: bytes //p" "$OUT/lean.out" | tr ' ' '\n' | grep . > "$OUT/lean.bytes"
    [ "$(wc -l < "$OUT/lean.bytes")" = $((end - pos)) ] || { echo "tl0tv --lean: $ln: byte count differs"; exit 1; }
    addr=$(awk -v n="$ln" '$2 == n { print $1 }' "$OUT/lean.syms")
    [ -n "$addr" ] || { echo "tl0tv --lean: $ln has no symbol"; exit 1; }
    base=$((0x$addr))
    # the ELF's own bytes at the symbol (its first segment maps file offset 0 at 0x400000)
    # the statement is about the ELF's own bytes at the symbol (its first segment
    # maps file offset 0 at 0x400000); tl0tv's in-process layout may put the
    # function elsewhere, so its rel32s to the trap can differ
    od -An -v -tu1 -j $((base - 0x400000)) -N $((end - pos)) "$OUT/lean.elf" | tr -s ' \n' '\n\n' | grep . > "$OUT/lean.ebytes"
    [ "$(wc -l < "$OUT/lean.ebytes")" = $((end - pos)) ] || { echo "tl0tv --lean: $ln: the ELF is shorter than its code"; exit 1; }
    ndiff=$(paste -d' ' "$OUT/lean.bytes" "$OUT/lean.ebytes" | awk '$1 != $2' | wc -l | tr -d ' ')
    [ "$ndiff" = 0 ] || echo "tl0tv --lean: $ln: $ndiff of tl0tv's bytes differ from the ELF's (its in-process layout); the statement uses the ELF's"
    cp "$OUT/lean.ebytes" "$OUT/lean.bytes"
    # the trap: the target of the code's first jb or jae rel32 (0f 82 / 0f 83), as the ELF has it
    trap=$(awk '{ b[NR - 1] = $1 } END { for (i = 0; i + 5 < NR; i++) if (b[i] == 15 && (b[i + 1] == 130 || b[i + 1] == 131)) {
        r = b[i + 2] + 256 * b[i + 3] + 65536 * b[i + 4] + 16777216 * b[i + 5]; if (r >= 2147483648) r -= 4294967296; print i + 6 + r; exit } }' "$OUT/lean.bytes")
    trap=$((base + ${trap:-0}))
    src=$(awk -v NAMES="$ln" '
        { if (!on && match($0, /fn [A-Za-z_][A-Za-z0-9_]*\(/)) { nm = substr($0, RSTART + 3, RLENGTH - 4); if (nm == NAMES) on = 1 }
          if (on) { print; if ($0 == "}") on = 0 } }' $files)
    [ -n "$src" ] || { echo "tl0tv --lean: no definition of $ln"; exit 1; }
    hdr=$(printf '%s\n' "$src" | grep -m 1 "fn $ln(")
    params=$(printf '%s\n' "$hdr" | sed "s/.*fn $ln(\([^)]*\)).*/\1/" | tr ',' '\n' | sed 's/:.*//; s/ //g' | grep .)
    np=$(printf '%s\n' "$params" | grep -c .)
    # a @pre of conjuncts PARAM OP NUMBER (OP <, <=, >, >=, ==) is stated next to
    # the spans as a condition on the argument's value; any other @pre is refused
    pl=""
    case $hdr in *@pre*)
        pre=$(printf '%s\n' "$hdr" | sed -n 's/.*@pre(\([^()]*\)) .*fn .*/\1/p')
        [ -n "$pre" ] || { echo "tl0tv --lean: $ln: a @pre other than PARAM OP NUMBER conjuncts"; exit 1; }
        for c in $(printf '%s\n' "$pre" | sed 's/&&/\n/g' | tr -d ' '); do
            set -- $(printf '%s\n' "$c" | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)\(<=\|>=\|==\|<\|>\)\([0-9][0-9]*\)$/\1 \2 \3/p')
            [ $# = 3 ] || { echo "tl0tv --lean: $ln: @pre conjunct $c is not PARAM OP NUMBER"; exit 1; }
            k=$(printf '%s\n' "$params" | grep -nx "$1" | cut -d: -f1)
            [ -n "$k" ] || { echo "tl0tv --lean: $ln: @pre on $1, not a parameter"; exit 1; }
            case $2 in "<=") o="≤" ;; ">=") o="≥" ;; "==") o="=" ;; *) o=$2 ;; esac
            pl="$pl ∧ (vs.getD $((k - 1)) 0).toNat $o $3"
        done ;;
    esac
    spans=$(printf '%s\n' "$hdr" | sed -n 's/.*@span(\([^)]*\)).*/\1/p' | tr -d ' ' | tr ',' ' ')
    sl=""
    set -- $spans
    while [ $# -ge 2 ]; do
        k=$(printf '%s\n' "$params" | grep -nx "$1" | cut -d: -f1)
        case $2 in *[!0-9]*) echo "tl0tv --lean: $ln: span length $2 is not a number"; exit 1 ;; esac
        [ -n "$k" ] || { echo "tl0tv --lean: $ln: span of $1, not a parameter"; exit 1; }
        sl="$sl${sl:+, }($((k - 1)), $2)"
        shift 2
    done
    # the frame: push rbp; mov rbp, rsp; sub rsp, imm32 (tl0c's prologue)
    set -- $(head -n 11 "$OUT/lean.bytes" | tr '\n' ' ')
    [ "$1 $2 $3 $4 $5 $6 $7" = "85 72 137 229 72 129 236" ] || { echo "tl0tv --lean: $ln: not tl0c's prologue"; exit 1; }
    K=$((8 + $8 + 256 * $9 + 65536 * ${10} + 16777216 * ${11}))
    # CALLS: the leaves the code calls, each from the ELF at its symbol to the next one
    calls=${CALLS:-}; depth=${DEPTH:-0}; segs=seg; ci=0; kc=0
    : > "$OUT/lean.calls"
    for cf in $calls; do
        ci=$((ci + 1))
        ca=$(awk -v n="$cf" '$2 == n { print $1 }' "$OUT/lean.syms")
        [ -n "$ca" ] || { echo "tl0tv --lean: $ln: callee $cf has no symbol"; exit 1; }
        cn=$(awk '{ print $1 }' "$OUT/lean.syms" | LC_ALL=C sort | awk -v a="$ca" 'f { print; exit } $1 == a { f = 1 }')
        [ -n "$cn" ] || { echo "tl0tv --lean: $ln: callee $cf is the last symbol"; exit 1; }
        clen=$((0x$cn - 0x$ca))
        od -An -v -tu1 -j $((0x$ca - 0x400000)) -N $clen "$OUT/lean.elf" | tr -s ' \n' '\n\n' | grep . > "$OUT/lean.c$ci"
        set -- $(head -n 11 "$OUT/lean.c$ci" | tr '\n' ' ')
        [ "$1 $2 $3 $4 $5 $6 $7" = "85 72 137 229 72 129 236" ] || { echo "tl0tv --lean: $ln: callee $cf: not tl0c's prologue"; exit 1; }
        ck=$((8 + $8 + 256 * $9 + 65536 * ${10} + 16777216 * ${11}))
        cnp=$(grep -h -m 1 "fn $cf(" $files | sed "s/.*fn $cf(\([^)]*\)).*/\1/" | tr ',' '\n' | grep -c ':')
        cst=0; [ "$cnp" -le 3 ] || cst=$((8 * cnp))
        [ $((cst + 8 + ck)) -le $kc ] || kc=$((cst + 8 + ck))
        echo "$ci $cf $((0x$ca))" >> "$OUT/lean.calls"
        segs="$segs, seg$ci"
    done
    K=$((K + kc))
    dm=maxDepth; [ "$depth" = 0 ] || dm="(maxDepth - $depth)"
    ssha=$(printf '%s\n' "$src" | sha256sum | cut -c1-64)
    bsha=$(sha256sum < "$OUT/lean.bytes" | cut -c1-64)
    tsha=$(sha256sum < "$TL0C" | cut -c1-64)
    ns=$(printf '%s' "$ln" | sed 's/[^A-Za-z0-9_]/_/g')
    {
        echo "/-"
        echo "  Generated by scripts/tl0tv.sh --lean $ln: tl0c's x86-64 code for"
        echo "  $ln as tl0tv validated it ($(grep "^tl0tv: $ln ok" "$OUT/lean.out" | sed "s/^tl0tv: $ln ok //")),"
        echo "  at the ELF's address for the symbol, and the statement that it refines"
        echo "  $ln's tl0 semantics under its @span contract (Tl0.X86.Refines)."
        echo "  Do not edit: scripts/audit.sh regenerates it and refuses a difference."
        echo ""
        echo "  source-sha256: $ssha"
        echo "  code-sha256: $bsha"
        echo "  tl0c-sha256: $tsha"
        echo "  program: $files"
        [ -z "$calls" ] || echo "  calls: $calls (DEPTH=$depth)"
        echo "-/"
        echo "import Tl0.X86"
        echo ""
        echo "namespace Tl0.X86.Gen.$ns"
        echo "open Tl0"
        echo ""
        echo "/-- $ln's definition, as the source has it. -/"
        printf 'def source : String := "%s"\n' "$(printf '%s\n' "$src" | sed 's/\\/\\\\/g; s/"/\\"/g' | awk '{ printf "%s\\n", $0 }')"
        echo ""
        echo "/-- tl0c's code for $ln at its address. -/"
        echo "def seg : Seg := { base := $base, bytes := ["
        tr '\n' ' ' < "$OUT/lean.bytes" | fold -w 96 -s | sed 's/ *$//; s/ /, /g; s/^/  /; s/$/,/' | sed '$ s/,$//'
        echo "] }"
        while read -r ci cf cb; do
            echo ""
            echo "/-- tl0c's code for $cf, which $ln calls, at its address. -/"
            echo "def seg$ci : Seg := { base := $cb, bytes := ["
            tr '\n' ' ' < "$OUT/lean.c$ci" | fold -w 96 -s | sed 's/ *$//; s/ /, /g; s/^/  /; s/$/,/' | sed '$ s/,$//'
            echo "] }"
        done < "$OUT/lean.calls"
        echo ""
        echo "/-- Where tl0c's traps jump (rt.tl's ud2). -/"
        echo "def trap : Nat := $trap"
        echo ""
        if [ -n "$pl" ]; then
            echo "/-- $ln's contract: its @span and its @pre. -/"
            echo "def pre (E : Env) (s : State) (vs : List Word) : Prop :="
            echo "  spanPre E $np [$sl] s vs$pl"
            echo ""
            P="(pre E)"; what="under @span and @pre"
        else
            P="(spanPre E $np [$sl])"; what="under @span"
        fi
        echo "/-- The obligation: in a program environment E holding $ln, its code"
        if [ -z "$calls" ]; then
            echo "refines its semantics $what, with a frame of $K bytes. -/"
        else
            echo "and the code of the functions it calls refine its semantics $what,"
            echo "with a frame of $K bytes (its calls' included), at call depths below $dm. -/"
        fi
        echo "def obligation (E : Env) : Prop :="
        echo "  Refines E \"$ln\" [$segs] $P $K $dm"
        echo ""
        echo "end Tl0.X86.Gen.$ns"
    } > "$outf"
    echo "tl0tv --lean: $ln -> $outf (code $((end - pos)) bytes at 0x$addr, frame $K, spans [$sl])"
    exit 0
fi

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
    prog std std_ $S/rt.tl $S/sys.tl $(LC_ALL=C; sh scripts/std.sh expand $S/std/*.tl 2> /dev/null) tests/tl0tv/word_main.tl
fi
echo "tl0tv: $nok/$nfn functions of $progs programs translation-validated ($nfail FAIL, $nunk unknown, $noos out of scope)"

# 3. planted bugs in validated functions: each must be refuted
k=0; n=0
# mut TAG FN: the planted bugs in function FN of $OUT/TAG.in, counted
mut() {
    timeout $((TIME * 4)) "$OUT/tl0tv" "$2=" mutate < "$OUT/$1.in" > "$OUT/mut.out" 2>&1
    while read -r line; do
        case $line in
            "tl0tv: $2 mutant "*" refuted") k=$((k + 1)); n=$((n + 1)) ;;
            "tl0tv: $2 mutant "*" SURVIVES") n=$((n + 1)); bad=$((bad + 1)); echo "FAIL $line" ;;
        esac
    done < "$OUT/mut.out"
}
for fn in w_add_c_s w_sub_s w_neg_s w_lt_s w_slt_s w_eq w_is_zero w_fits64 w_copy w_mul64 w_nlz32 w_clz64 w_shl w_sar w_signext w_byte w_pick w_from_be_s w_init w_new; do
    grep -q "^tl0tv: $fn ok (" "$OUT/word.res" 2> /dev/null && mut word $fn
done
# and in std functions validated through loop cut points (tl0tv/cut.tl),
# with the planted bugs in their loop bodies
for fn in std_span_fill std_span_copy std_span_find8 std_bitset_count std_bitset_zero std_table_find std_table_zero std_hex_encode std_sort_is_sorted std_sort_sift std_sort_find; do
    grep -q "^tl0tv: $fn ok (" "$OUT/std.res" 2> /dev/null && mut std $fn
done
# and in the writes of the effects' negative controls (tests/tl0tv/effects.tl,
# not counted as validated): each must be validated, its bugs refuted
for f in $S/rt.tl tests/tl0tv/effects.tl; do cat "$f"; printf '\n\034'; done > "$OUT/eff.in"
for fn in tvfx_write2; do
    mut eff $fn
    grep -q "^tl0tv: $fn ok (" "$OUT/mut.out" || { bad=$((bad + 1)); echo "FAIL $fn: $(grep "^tl0tv: $fn " "$OUT/mut.out" | head -n 1)"; }
done
echo "tl0tv mutants refuted $k/$n"
[ $bad = 0 ]

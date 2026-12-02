#!/bin/sh
# The claims audit (docs/CLAIMS.md, scripts/claims.sh): every row
# docs/claims.list marks proved or validated must stand on its evidence.
#
# (a) Lean: no source under lean/Tl0 says sorry, native_decide or bv_decide;
#     every theorem a proved row cites, and every one lean/Axioms.lean names
#     (scripts/lean-axioms.sh), depends on no axiom but propext, Quot.sound
#     and Classical.choice (#print axioms: sorryAx and Lean.ofReduceBool,
#     which native_decide and bv_decide add, are refused).
# (b) A proved row's theorem exists, and its statement names the code it is
#     about: the function "about" names first (the others are its callees)
#     appears in it (a machine-code row's
#     statement is its generated obligation, which must say Refines E "FN"),
#     or for a whole-file row (FILE:-) the theorem is declared in FILE; the
#     definitions still have the row's sha256; a "copy" (the file the Lean
#     side parses) equals them byte for byte; a "gen" file (scripts/tl0tv.sh
#     --lean) records that sha256, carries the same source, and its code
#     bytes and address are those this seed/tlc gives the symbol in the
#     program it names (rebuilt here; the seed that generated it is recorded,
#     and a later seed that emits the same code keeps the proof).
# (c) A validated row's results (docs/claims/tl0tv.tsv) were made at this
#     seed, and each function tl0tv validated still has its definition and
#     its callees' (scripts/claims.sh --closure): a stale row is refused.
#
#   scripts/audit.sh [--no-lean] [--list FILE] [--tsv FILE] [--extra FILE.lean]
#
# --no-lean skips (a) and the Lean half of (b) (CI without elan); --list and
# --tsv audit another ledger and table (tests/claims/run.sh's planted
# failures); --extra adds Lean declarations to the checked file. Prints one
# "audit: FAIL ..." line per refusal and exits 1 on any; needs elan
# (~/.elan/bin or PATH) unless --no-lean. GROUP=claims in scripts/test.sh.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
PATH=$PATH:$HOME/.elan/bin
TL0C=${TL0C:-seed/tlc}
lean=1 list=docs/claims.list tsv=docs/claims/tl0tv.tsv extra=
while [ $# -gt 0 ]; do
    case $1 in
    --no-lean) lean=0 ;;
    --list) list=$2; shift ;;
    --tsv) tsv=$2; shift ;;
    --extra) extra=$2; shift ;;
    *) echo "usage: $0 [--no-lean] [--list FILE] [--tsv FILE] [--extra FILE.lean]" >&2; exit 2 ;;
    esac
    shift
done
T=$(mktemp -d "${TMPDIR:-/tmp}/audit.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
bad=0
# generated files in lean/ (which lake build Tl0 compiles) whose address or
# bytes this seed no longer gives: the proofs reading them cannot build
stale_gen=""
fail() { echo "audit: FAIL $*"; bad=$((bad + 1)); }
sha() { sha256sum | cut -c1-64; }
seed=$(sha < seed/tlc)

CLAIMS_LIST=$list sh scripts/claims.sh --rows > "$T/rows" || { fail "cannot read $list"; exit 1; }
np=0 nv=0
# ---- (b) without Lean, and the theorem list for (a) ----
: > "$T/thms"
while read -r id st thm about want copy gen; do
    case $st in
    proved)
        np=$((np + 1))
        [ "$thm" != - ] || { fail "$id: proved, but names no theorem"; continue; }
        [ "$about" != - ] && [ "$want" != - ] || { fail "$id: proved, but no about and sha"; continue; }
        echo "$id $thm $about" >> "$T/thms"
        f=${about%%:*}
        got=$(sh scripts/claims.sh --about "$about")
        [ "$got" = "$want" ] || fail "$id: $f changed since the proof (sha256 $(echo "$got" | cut -c1-12), the row says $(echo "$want" | cut -c1-12)): stale"
        fns=$(echo "${about#*:}" | tr ',' ' ')
        if [ "$copy" != - ]; then
            if [ ! -f "$copy" ]; then fail "$id: no copy $copy"
            else
                awk -v NAMES="$fns" '
                BEGIN { n = split(NAMES, a, " "); for (i = 1; i <= n; i++) w[a[i]] = 1 }
                { if (!on && match($0, /fn [A-Za-z_][A-Za-z0-9_]*\(/)) { nm = substr($0, RSTART + 3, RLENGTH - 4); if (nm in w) on = 1 }
                  if (on) { print; if ($0 == "}") on = 0 } }' "$f" | cmp -s - "$copy" || fail "$id: $copy is not $f's definitions of $fns"
            fi
        fi
        if [ "$gen" != - ]; then
            if [ ! -f "$gen" ]; then fail "$id: no generated statement $gen"; continue; fi
            fn=$(echo $fns | cut -d' ' -f1)
            [ "$(sed -n 's/^  source-sha256: //p' "$gen")" = "$(sh scripts/claims.sh --about "$f:$fn")" ] || fail "$id: $gen was generated from another $fn (source-sha256)"
            # tl0c-sha256 records the seed that generated it; what binds the proof to
            # this seed is the byte and address comparison below (a seed that emits
            # the same code for the function keeps the proof)
            # the segments: seg for fn, seg1.. for the leaves its "calls:" line names, in order
            calls=$(sed -n 's/^  calls: \([^(]*\) (DEPTH=[0-9]*)$/\1/p' "$gen")
            segl=seg; i=0; for c in $calls; do i=$((i + 1)); segl="$segl, seg$i"; done
            grep -qF "  Refines E \"$fn\" [$segl] " "$gen" || fail "$id: $gen's obligation is not Refines E \"$fn\" [$segl]"
            # the source string: the definitions, escaped as scripts/tl0tv.sh --lean writes them
            s=$(awk -v NAMES="$fn" '{ if (!on && match($0, /fn [A-Za-z_][A-Za-z0-9_]*\(/)) { nm = substr($0, RSTART + 3, RLENGTH - 4); if (nm == NAMES) on = 1 }
                  if (on) { print; if ($0 == "}") on = 0 } }' "$f" | sed 's/\\/\\\\/g; s/"/\\"/g' | awk '{ printf "%s\\n", $0 }')
            grep -qxF "def source : String := \"$s\"" "$gen" || fail "$id: $gen's source string is not $f's $fn"
            # the bytes and the address: rebuild the program the generator names
            prog=$(sed -n 's/^  program: //p' "$gen")
            [ -n "$prog" ] || { fail "$id: $gen names no program"; continue; }
            for x in $prog; do sed -e 's/^[[:space:]]*use[[:space:]][[:space:]]*std::.*;//' "$x"; printf '\n\034'; done > "$T/prog.in"
            "$TL0C" build0 < "$T/prog.in" > "$T/prog.elf" 2> /dev/null && "$TL0C" build0 syms < "$T/prog.in" > "$T/prog.syms" 2> /dev/null ||
                { fail "$id: seed/tlc does not build $prog"; continue; }
            addr=$(awk -v n="$fn" '$2 == n { print $1 }' "$T/prog.syms")
            [ -n "$addr" ] || { fail "$id: no symbol $fn"; continue; }
            # the command that regenerates this file at this seed
            regen="sh scripts/tl0tv.sh --lean $fn $gen $prog"
            [ -z "$calls" ] || regen="CALLS='$calls' DEPTH=$(sed -n 's/^  calls: .*(DEPTH=\([0-9]*\))$/\1/p' "$gen") $regen"
            i=0
            for sf in $fn $calls; do
                sn=seg; [ $i = 0 ] || sn=seg$i
                i=$((i + 1))
                addr=$(awk -v n="$sf" '$2 == n { print $1 }' "$T/prog.syms")
                [ -n "$addr" ] || { fail "$id: no symbol $sf"; continue; }
                sed -n "/^def $sn : Seg := /,/\] }$/p" "$gen" > "$T/seg"
                base=$(sed -n "s/^def $sn : Seg := { base := \([0-9]*\),.*/\1/p" "$T/seg")
                if [ "$base" != "$((0x$addr))" ]; then
                    fail "$id: $gen puts $sf at $base, the ELF at $((0x$addr)): tl0c moved the code; regenerate X86Gen ($regen) and move the proof's code list and addresses with it"
                    case "$gen" in lean/*) case " $stale_gen " in *" $gen "*) ;; *) stale_gen="$stale_gen $gen" ;; esac ;; esac
                fi
                sed '1d; $ s/\] }$//' "$T/seg" | tr -d ' ' | tr ',' '\n' | grep . > "$T/gbytes"
                od -An -v -tu1 -j $((0x$addr - 0x400000)) -N "$(wc -l < "$T/gbytes")" "$T/prog.elf" | tr -s ' \n' '\n\n' | grep . > "$T/ebytes"
                if ! cmp -s "$T/gbytes" "$T/ebytes"; then
                    fail "$id: $gen's code bytes are not the ELF's for $sf: regenerate X86Gen ($regen) and follow in the proof"
                    case "$gen" in lean/*) case " $stale_gen " in *" $gen "*) ;; *) stale_gen="$stale_gen $gen" ;; esac ;; esac
                fi
                # the function ends where the bytes do: the next symbol
                next=$(awk '{ print $1 }' "$T/prog.syms" | LC_ALL=C sort | awk -v a="$addr" 'f { print; exit } $1 == a { f = 1 }')
                [ -z "$next" ] || [ $((0x$next - 0x$addr)) = "$(wc -l < "$T/gbytes")" ] || fail "$id: $gen's code is not the whole of $sf ($(wc -l < "$T/gbytes") of $((0x$next - 0x$addr)) bytes)"
            done
        fi
        ;;
    validated)
        nv=$((nv + 1)) ;;
    esac
done < "$T/rows"

# ---- (c) the validated table ----
if [ "$nv" -gt 0 ]; then
    if [ ! -f "$tsv" ]; then fail "validated rows, but no $tsv (scripts/claims.sh --tl0tv)"
    else
        was=$(sed -n 's/^# seed-sha256 //p' "$tsv")
        [ "$was" = "$seed" ] || fail "$tsv: tl0tv ran at seed $(echo "$was" | cut -c1-12), this one is $(echo "$seed" | cut -c1-12): every row is stale (scripts/claims.sh --tl0tv)"
        CLAIMS_TSV=$tsv sh scripts/claims.sh --tl0tv-fresh > "$T/fresh" 2> "$T/stale" || :
        while read -r s; do [ -z "$s" ] || fail "$tsv: $s changed (or a callee did) since tl0tv validated it: stale"; done < "$T/stale"
    fi
fi

# ---- (a) and the Lean half of (b) ----
nt=$(wc -l < "$T/thms" | tr -d ' ')
if [ "$lean" = 1 ]; then
    command -v lake > /dev/null || { echo "audit: no lake (install elan, or --no-lean)" >&2; exit 2; }
    if grep -rnE '\b(sorry|native_decide|bv_decide)\b' lean/Tl0 lean/Tl0.lean lean/Main.lean; then
        fail "sorry, native_decide or bv_decide in lean/"
    fi
    if [ -n "$stale_gen" ]; then
        # the proofs about a stale file fail to build for the same reason: say that, once
        fail "lake build Tl0 skipped: regenerate X86Gen first, then move the proofs that read these files with it:$stale_gen"
        echo "audit: $bad refusals ($np proved, $nv validated rows)"
        exit 1
    fi
    (cd lean && nice -n 10 lake build Tl0 > "$T/build.log" 2>&1) || { tail -n 20 "$T/build.log"; fail "lake build Tl0"; }
    {
        echo "import Tl0"
        [ -z "$extra" ] || cat "$extra"
        echo "set_option pp.funBinderTypes true"
        while read -r id thm about; do
            echo "#check @$thm"
            echo "#print axioms $thm"
        done < "$T/thms"
    } > lean/.audit_$$.lean
    (cd lean && nice -n 10 lake env lean .audit_$$.lean) > "$T/lean.out" 2>&1
    rm -f lean/.audit_$$.lean
    # one block per theorem: its #check, then its axioms
    while read -r id thm about; do
        blk=$(awk -v t="$thm" '
            !on && (index($0, "@" t " ") == 1 || index($0, t " ") == 1 || index($0, "@" t ":") == 1 || index($0, t ":") == 1) { on = 1 }
            on { print }
            on && /^'"'"'/ { exit }' "$T/lean.out")
        if [ -z "$blk" ]; then fail "$id: no theorem $thm ($(grep -m 1 "error" "$T/lean.out" | cut -c1-160))"; continue; fi
        ax=$(printf '%s\n' "$blk" | grep -E "^'[^']+' (depends on axioms|does not depend on any axioms)")
        [ -n "$ax" ] || { fail "$id: no axioms line for $thm"; continue; }
        other=$(printf '%s\n' "$ax" | sed -n 's/.*depends on axioms: \[//p' | sed 's/\]$//' | tr ',' '\n' | sed 's/^ *//' | grep -vxE 'propext|Quot.sound|Classical.choice' | grep . | paste -sd ' ' -)
        [ -z "$other" ] || fail "$id: $thm depends on $other"
        stmt=$(printf '%s\n' "$blk" | grep -v "^'")
        f=${about%%:*}; fns=${about#*:}
        if [ "$fns" = - ]; then
            short=${thm##*.}
            grep -qE "^(@\[[^]]*\] )?(private )?theorem $short\b" "$f" || fail "$id: $thm is not declared in $f"
        else
            # the statement names the row's function (the first of about; the rest
            # are what it calls): as a string, or as the generated obligation for it
            fn=$(echo "$fns" | cut -d, -f1)
            printf '%s\n' "$stmt" | grep -qE "\"$fn\"|Gen\.$fn\.obligation" || fail "$id: the statement of $thm does not name $fn"
        fi
    done < "$T/thms"
    if [ "$list" = docs/claims.list ]; then
        sh scripts/lean-axioms.sh > "$T/axioms" 2>&1 || { tail -n 5 "$T/axioms"; fail "scripts/lean-axioms.sh"; }
    fi
fi
if [ $bad -gt 0 ]; then echo "audit: $bad refusals ($np proved, $nv validated rows)"; exit 1; fi
if [ "$lean" = 1 ]; then how="$nt theorems kernel-checked, axioms only propext, Quot.sound, Classical.choice, statements name their code"; else how="Lean skipped (--no-lean)"; fi
echo "audit: ok: $np proved rows ($how; sources, copies and generated code unchanged), $nv validated rows ($(CLAIMS_TSV=$tsv sh scripts/claims.sh --tl0tv-fresh 2> /dev/null) functions fresh at this seed)"

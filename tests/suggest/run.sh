#!/bin/sh
# tests/suggest (src-tl/tl0c/suggest.tl, scripts/suggest.sh): tlc check0
# --suggest and --facts print check0's report byte for byte and then their
# lines, which match each ok_*.tl's .suggest and .facts goldens; scripts/
# suggest.sh --apply (SUGGEST_KINDS=all) inserts every suggestion into a
# copy, after which check0 passes, the ELF is the same bytes and nothing is
# left to suggest; the tl-ledger program ledger.tl takes the facts clauses
# tlc facts --suggest prints (--ledger --apply), after which tlc check
# passes, tlc gen's code is the same bytes and no op is left.
#
#   TL0C=path  the compiler (default seed/tlc)
set -u
cd "$(dirname "$0")/../.."
ROOT=$PWD
TL0C=${TL0C:-$ROOT/seed/tlc}
case $TL0C in /*) ;; *) TL0C=$ROOT/$TL0C ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/sgtest.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
fail=0
bad() { echo "FAIL suggest: $1"; fail=1; }
nins='s/@insns([0-9]*)/@insns(N)/; s/insns inferred [0-9][0-9]*/insns inferred N/'
for f in tests/suggest/ok_*.tl; do
    b=${f%.tl}; n=${f##*/}
    "$TL0C" check0 < "$f" > "$T/plain" 2>&1
    for fl in suggest facts; do
        "$TL0C" check0 --$fl < "$f" > "$T/$fl" 2>&1
        head -n "$(wc -l < "$T/plain")" "$T/$fl" | cmp -s - "$T/plain" || bad "$n: check0 --$fl changes check0's report"
        # cost.tl's bounds follow the code gen.tl emits, which other work
        # changes: the goldens pin every line but those numbers
        if [ $fl = suggest ]; then grep '^suggest' "$T/$fl"; else grep '^cert \|^audit' "$T/$fl"; fi | sed "$nins" > "$T/got"
        if [ -f "$b.$fl" ]; then
            sed "$nins" "$b.$fl" > "$T/want"
            cmp -s "$T/got" "$T/want" || bad "$n: --$fl differs from $b.$fl: $(diff "$T/want" "$T/got" | head -n 4 | tr '\n' ' ')"
        else
            bad "$n: no golden $b.$fl"
        fi
    done
    # --apply on a copy, in a root of its own
    rm -rf "$T/r"; mkdir -p "$T/r/scripts" "$T/r/t"
    cp scripts/suggest.sh "$T/r/scripts/"; cp "$f" "$T/r/t/$n"
    "$TL0C" build0 < "$f" > "$T/elf0" 2> /dev/null || bad "$n: does not build"
    (cd "$T/r" && SUGGEST_KINDS=all TL0C=$TL0C bash scripts/suggest.sh --apply "t/$n") > "$T/ap" 2>&1 || bad "$n: --apply exited $?: $(tail -n 2 "$T/ap")"
    k=$(grep -c '^suggest ' "$b.suggest"); [ "$k" = 0 ] || grep -q "^applied $k suggestions" "$T/ap" || bad "$n: --apply kept fewer than its $k suggestions: $(tr '\n' ' ' < "$T/ap" | cut -c1-300)"
    "$TL0C" check0 < "$T/r/t/$n" > "$T/ck" 2>&1
    grep '^violation ' "$T/ck" | grep -qv '^violation 78 ' && bad "$n: check0 fails after --apply"
    "$TL0C" build0 < "$T/r/t/$n" > "$T/elf1" 2> /dev/null && cmp -s "$T/elf0" "$T/elf1" || bad "$n: the ELF differs after --apply"
    "$TL0C" check0 --suggest < "$T/r/t/$n" 2>&1 | grep -q '^suggest: total 0 span 0 pre 0 insns 0 pure_in 0 stage 0$' || bad "$n: suggestions left after --apply"
done
# tl-ledger: facts clauses
(cd tests/suggest && "$TL0C" facts --suggest ledger.tl) > "$T/fx" 2>&1 || bad "ledger.tl: tlc facts --suggest exited $?"
cmp -s "$T/fx" tests/suggest/ledger.facts || bad "ledger.tl: tlc facts --suggest differs from ledger.facts: $(diff tests/suggest/ledger.facts "$T/fx" | head -n 4 | tr '\n' ' ')"
rm -rf "$T/r"; mkdir -p "$T/r/scripts" "$T/r/t"
cp scripts/suggest.sh "$T/r/scripts/"; cp tests/suggest/ledger.tl "$T/r/t/"
(cd "$T/r" && TL0C=$TL0C bash scripts/suggest.sh --ledger --apply t/ledger.tl) > "$T/ap" 2>&1 || bad "ledger.tl: --ledger --apply exited $?: $(tail -n 2 "$T/ap")"
grep -q '^applied 2 facts clauses' "$T/ap" || bad "ledger.tl: not 2 clauses applied: $(tail -n 1 "$T/ap")"
(cd "$T/r/t" && "$TL0C" check ledger.tl) > /dev/null 2>&1 || bad "ledger.tl: tlc check fails with the clauses"
(cd "$T/r/t" && "$TL0C" facts --suggest ledger.tl) 2>&1 | grep -q '^suggest: ops 0$' || bad "ledger.tl: ops left after --apply"
[ $fail = 0 ] && echo "PASS suggest"
exit $fail

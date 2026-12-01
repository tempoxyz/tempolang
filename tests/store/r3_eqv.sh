#!/bin/sh
# r3's incremental root equals a from-scratch root, for any number of
# closes (store/drivers/r3_eqv.tl: a model check of the hot-leaf deferral
# whose transitions are store/r3.tl's own functions on a real engine).
# Builds the proof from the tree and runs it (it must hold), then refutes
# planted edits of the deferral's rules: each is built into a copy of
# store/r3.tl and the proof must fail with a counterexample (the replay on
# a real engine says whether the roots differ there too). An edit that only
# costs hashing (a listed leaf's first mark dropped) is no root bug: the
# proof must still hold for it.
#
#   sh tests/store/r3_eqv.sh      (TLC: the compiler, default seed/tlc)
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-seed/tlc}
case $TLC in /*) ;; *) TLC=$PWD/$TLC ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/r3eqv.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
L=$PWD/src-tl/tests/r3_eqv.files
fail=0
# build SRCDIR OUT: the proof from SRCDIR's copy of src-tl
build() {
    (cd "$1" && for f in $(cat "$L"); do cat "$f"; printf '\n\034'; done) > "$2.src" &&
        "$TLC" build0 < "$2.src" > "$2" 2> "$2.err" && chmod +x "$2"
}
t0=$(date +%s)
build src-tl "$T/eqv" || { echo "r3_eqv: FAIL build: $(head -c 200 "$T/eqv.err")"; exit 1; }
out=$("$T/eqv" 2>&1); rc=$?
printf '%s\n' "$out"
[ $rc -eq 0 ] || fail=1
t1=$(date +%s)
# mutant NAME EXPECT PERL: EXPECT fail (refuted) or hold (not a root bug)
k=0; n=0
mutant() {
    d=$T/m.$1; mkdir -p "$d/src"
    # a copy of the build list's files, store/r3.tl edited
    for f in $(cat "$L"); do mkdir -p "$d/src/$(dirname "$f")"; cp "src-tl/$f" "$d/src/$f"; done
    perl -0pe "$3" src-tl/store/r3.tl > "$d/src/store/r3.tl"
    if cmp -s src-tl/store/r3.tl "$d/src/store/r3.tl"; then echo "r3_eqv: FAIL mutant $1: the edit did not apply"; fail=1; return; fi
    build "$d/src" "$d/bin" || { echo "r3_eqv: FAIL mutant $1: build: $(head -c 200 "$d/bin.err")"; fail=1; return; }
    o=$("$d/bin" 2>&1); c=$?
    if [ "$2" = hold ]; then
        if [ $c -eq 0 ]; then echo "r3_eqv: holds for $1 (no root bug)"; else echo "r3_eqv: FAIL $1 should hold: $(printf '%s' "$o" | tail -n 3 | tr '\n' ' ')"; fail=1; fi
        return
    fi
    n=$((n + 1))
    if [ $c -eq 1 ] && printf '%s\n' "$o" | grep -q '^r3_eqv: FAIL: a close hashes'; then
        k=$((k + 1))
        echo "r3_eqv: refuted $1: $(printf '%s\n' "$o" | grep '^r3_eqv: trace' | sed 's/^r3_eqv: //'); $(printf '%s\n' "$o" | grep '^r3_eqv: replay' | sed 's/^r3_eqv: //')"
    else
        echo "r3_eqv: FAIL mutant $1 survives: exit $c $(printf '%s' "$o" | tail -n 2 | tr '\n' ' ')"; fail=1
    fi
}
# 1812e072's old rule: the count goes on from the 8-bit close number alone
mutant old-rule fail 's/let ep: R3Cl8 = /let ep = /; s/if ep == cur && \(cnt < 2 \|\| \(h & R3_H_HL\) != 0 \|\| r3_canary == 22\) \{/if ep == cur {/; s/ && \(\(h & R3_H_HL\) != 0 \|\| r3_canary == 22\) \{/ {/; s/\n        let hn = r3_nd\(l\);\n        store64\(hn, load64\(hn\) \| R3_H_HL\);//; s/\n                \/\/ no longer listed: the next close.s writes count afresh\n                store64\(cn, hd & not\(R3_H_HL\)\);//'
# the close's walk leaves R3_H_HL set
mutant hl-kept fail 's/\n                store64\(cn, hd & not\(R3_H_HL\)\);//'
# a hash-ahead pass skips a leaf hot by its close number alone
mutant hot-skip fail 's/ && \(\(h & R3_H_HL\) != 0 \|\| r3_canary == 22\) \{/ {/'
# the count goes on below 3 without the list
mutant count-3 fail 's/if ep == cur && \(cnt < 2 /if ep == cur && (cnt < 3 /'
# hot in the close before: counted on instead of listed again
mutant prev-close fail 's/(\} else if ep == \(\(cur \+ 255\) & 255\) && cnt >= 2 \{\n\s*cnt = )2;/$1\x33;/'
# not a root bug either: with a full list a hot write marks as a cold one
# (r3_heat starts a leaf that is hot but unlisted at 1 again), so the
# r3_hlfull check in r3_written decides nothing (R3HotList has no Full ->
# Full edge, so the edit also guards the list-full store, which the u64 flag
# made a no-op store of 1 over 1)
mutant full-nomark hold 's/    if r3_hlfull == R3HotList\.Full \{\n        return r3_mark\(r3_np\);\n    \}\n    if h == 2 \{/    if h == 2 {/; s/\n            r3_hlfull = R3HotList\.Full;\n            return r3_mark\(r3_np\);/\n            if r3_hlfull == R3HotList.Room {\n                r3_hlfull = R3HotList.Full;\n            }\n            return r3_mark(r3_np);/'
# not a root bug: a listed leaf's first write marks nothing (the close
# walks it)
mutant list-nomark hold 's/        r3_nhl = n \+ 1;\n(\s*\/\/[^\n]*\n)*\s*return r3_mark\(r3_np\);/        r3_nhl = n + 1;\n        return 0;/'
t2=$(date +%s)
echo "r3_eqv: mutants refuted $k/$n (proof $((t1 - t0)) s with its build, mutants $((t2 - t1)) s)"
[ $fail -eq 0 ] && [ $k -eq $n ]

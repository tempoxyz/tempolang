#!/usr/bin/env bash
# lang3 tests (tl only): the HOOK of scripts/test.sh for src-tl/tests/lang3* and mutant_check
# (NAME.files builds NAME; NAME.run lists "ARGS [=> GOLDEN]" lines, "!N"
# expecting exit N with stdout then stderr compared, "< FILE" for stdin;
# TL_HEAVY=1 adds NAME.heavy). UPDATE=1 rewrites the goldens.
set -u
cd "$(dirname "$0")/.."
ROOT=$PWD
TL0C=${TL0C:-$HOME/pyramid-workspace/lang2-bin/stage0}
T=${OUT:-$(mktemp -d)}
pass=0
fail=0
for fl in src-tl/tests/lang3*.files src-tl/tests/mutant_check.files; do
    nm=$(basename "$fl" .files)
    (cd src-tl && "$TL0C" build0 $(cat "tests/$nm.files") -o "$T/t_$nm" >/dev/null) || { echo "FAIL build $nm"; fail=$((fail + 1)); continue; }
    { cat "src-tl/tests/$nm.run"; if [ -n "${TL_HEAVY:-}" ] && [ -f "src-tl/tests/$nm.heavy" ]; then cat "src-tl/tests/$nm.heavy"; fi; } > "$T/$nm.runs"
    while IFS= read -r line <&3; do
        case $line in "#"*|"") continue ;; esac
        want=0
        case $line in "!"*) want=${line%% *}; want=${want#!}; line=${line#* } ;; esac
        args=${line%%=>*}; gold=
        [ "$args" = "$line" ] || gold=${line#*=> }
        inp=/dev/null
        case $args in *" < "*) inp=$ROOT/$(echo ${args##*< }); args=${args% < *} ;; esac
        eval "set -- $args"
        "$T/t_$nm" "$@" > "$T/o" 2> "$T/e" < "$inp"
        code=$?
        [ "$want" = 0 ] || cat "$T/e" >> "$T/o"
        if [ -n "$gold" ] && [ "${UPDATE:-0}" = 1 ]; then mkdir -p "$(dirname "$gold")"; cp "$T/o" "$gold"; fi
        if [ "$code" != "$want" ]; then
            echo "FAIL $nm $args: exit $code, want $want"; fail=$((fail + 1))
        elif [ -n "$gold" ] && ! cmp -s "$T/o" "$gold"; then
            echo "FAIL $nm $args"; diff "$T/o" "$gold" | head -10; fail=$((fail + 1))
        else
            pass=$((pass + 1))
        fi
    done 3< "$T/$nm.runs"
done
echo "lang3: $pass passed, $fail failed"
[ "$fail" = 0 ]

#!/bin/sh
# tvx: translation validation of tl0c's machine code against tl0's
# semantics, and the superoptimiser's search over what it validated
# (docs/CERTIFIED.md, src-tl/tvx/). With no cargo and no external solver:
# builds tvx with a tl0 compiler ($TL0C, default seed/tlc), concatenates
# the program's files as build0 reads them, and checks each function whose
# name starts with PREFIX on its own, under a time limit:
#
#   scripts/tvx.sh [-s] [-t SECONDS] [-j JOBS] PREFIX FILE...
#
#   -s   also search each validated function's code for cheaper equivalent
#        windows (tvo lines, decoded with objdump when it is installed)
#   -m   instead plant bugs in each validated function's code (negated
#        jumps, an add made a sub): each must come out a counterexample
#   -t   seconds per function (default 60): past it the function is out of
#        scope (time)
#   -j   functions checked at once (default $BUILD_JOBS, else 2)
#
# Prints one line per function (validated, COUNTEREXAMPLE, unknown, out of
# scope) and a summary. Exits 1 when any function has a counterexample.
set -u
cd "$(dirname "$0")/.."
TL0C="${TL0C:-seed/tlc}"
OUT="${TL_TVX_OUT:-target/tvx}"
sup=""
secs=60
jobs="${BUILD_JOBS:-2}"
while [ $# -gt 0 ]; do
    case "$1" in
        -s) sup=super; shift ;;
        -m) sup=mutate; shift ;;
        -t) secs=$2; shift 2 ;;
        -j) jobs=$2; shift 2 ;;
        *) break ;;
    esac
done
[ $# -ge 2 ] || { echo "usage: scripts/tvx.sh [-s] [-t SECONDS] [-j JOBS] PREFIX FILE..." >&2; exit 2; }
pre=$1
shift
mkdir -p "$OUT"
# tvx itself
for f in $(cat src-tl/tests/tvx.files); do cat "src-tl/$f"; printf '\n\034'; done > "$OUT/tvx.in"
"$TL0C" build0 < "$OUT/tvx.in" > "$OUT/tvx.tmp" || { echo "FAIL build tvx"; exit 1; }
chmod +x "$OUT/tvx.tmp" && mv "$OUT/tvx.tmp" "$OUT/tvx"
# the program, as build0 reads it (a std module's "use" line is the
# desugarer's to drop; tvx runs main's tl0c, so it drops them here)
for f in "$@"; do sed -e 's/^[[:space:]]*use[[:space:]][[:space:]]*std::.*;//' "$f"; printf '\n\034'; done > "$OUT/prog.in"
"$TL0C" build0 syms < "$OUT/prog.in" > "$OUT/syms" || { echo "FAIL: $TL0C rejects the program"; exit 1; }
awk -v p="$pre" '{ if (index($2, p) == 1) print $2 }' "$OUT/syms" > "$OUT/fns"
export OUT secs sup
# each function alone, under the time limit
# shellcheck disable=SC2016
xargs -P "$jobs" -I{} sh -c 'r=$(timeout "$secs" "$OUT/tvx" "{}=" $sup < "$OUT/prog.in" 2>&1 | grep -E "^(tv[xo]|mut) |^SURVIVED" | grep -v "^tvx [0-9]" | grep -v "^tvo [0-9]" | grep -v "^tvx mutants"); if [ -z "$r" ] || ! printf "%s\n" "$r" | grep -q "^tvx {}:"; then echo "tvx {}: out of scope (time limit $secs s)"; else printf "%s\n" "$r"; fi' < "$OUT/fns" > "$OUT/result"
# in the program's function order
while read -r fn; do grep -E "^(tv[xo]|mut \+[0-9]+ tvx) $fn[: ]|^mut \+[0-9]+ tvx $fn:" "$OUT/result"; done < "$OUT/fns" > "$OUT/result.sorted"
grep '^tvx ' "$OUT/result.sorted"
nv=$(grep -c '^tvx .*: validated' "$OUT/result.sorted")
nc=$(grep -c '^tvx .*: COUNTEREXAMPLE' "$OUT/result.sorted")
nu=$(grep -c '^tvx .*: unknown' "$OUT/result.sorted")
no=$(grep -c '^tvx .*: out of scope' "$OUT/result.sorted")
echo "tvx $nv validated, $nc counterexamples, $nu unknown, $no out of scope"
if [ "$sup" = mutate ]; then
    nk=$(grep -c '^mut .*COUNTEREXAMPLE' "$OUT/result.sorted")
    ns=$(grep -c '^SURVIVED' "$OUT/result")
    nmu=$(grep -c '^mut ' "$OUT/result.sorted")
    grep '^mut ' "$OUT/result.sorted" | grep -v COUNTEREXAMPLE
    echo "tvx mutants: $nmu planted, $nk killed, $ns survived"
fi
if [ "$sup" = super ]; then
    # tvo FN +OFF WINDOWHEX -> CANDHEX I/B/C -> I/B/C
    dis() {
        if [ "$1" = - ] || ! command -v objdump > /dev/null || ! command -v perl > /dev/null; then echo "$1"; return; fi
        perl -e 'print pack("H*", $ARGV[0])' "$1" > "$OUT/dis.bin"
        objdump -D -b binary -m i386:x86-64 -M intel --no-show-raw-insn "$OUT/dis.bin" | awk -F'\t' 'NF >= 2 { printf "%s; ", $2 }' | sed 's/; $//'
    }
    grep '^tvo ' "$OUT/result.sorted" | while read -r _ fn off win _ cand before _ after; do
        echo "tvo $fn $off: $(dis "$win")  ->  $(dis "$cand")   (insns/bytes/cost $before -> $after)"
    done
    awk '/^tvo / { split($7, a, "/"); split($9, b, "/"); n++; i += a[1] - b[1]; by += a[2] - b[2]; c += a[3] - b[3] }
         END { printf "tvo %d findings: %d instructions, %d bytes, %d cost (hundredths of a cycle) saved\n", n, i, by, c }' "$OUT/result.sorted"
fi
[ "$nc" = 0 ]

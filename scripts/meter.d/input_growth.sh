#!/bin/sh
# Input growth (docs/ARCHITECTURE.md, "Memory bounds", "Input growth"):
# tlc check0 over the node builds (the follower with the state stubs and
# with STATE_FILES=full, the validator with FULL_R3=1 and STATE_FILES=full
# and xe, and STATE_FILES=disk3 when that build builds); in each, what the
# @input entries reach (check0's fn lines that say "run input"), and of
# that, every function with a runalloc or lazy line whose size is input
# (check0's "size input": no constant bound proven, tl0c/safety.tl
# sf_zsite; warm sites are listed apart and not counted) or that carries
# @mem_grow. Counted once by name over the builds, one "input_growth FILE
# FN (BUILDS; BUILD:KIND@LINE ...)" line each (LINE: the site's line in
# that build's program). Ratchet: ARCHITECTURE.md's "Input growth
# ratchet:" line (it only falls).
# env: METER_DIR (scripts/meter.sh's), TL0C (default seed/tlc),
# BUILD_JOBS (builds at once, default 5), IG_BUILDS (the builds, default
# all five: tests/bugrev/input_growth.sh names one)
set -eu
tlc=${TL0C:-seed/tlc}
case $tlc in /*) ;; *) tlc=$PWD/$tlc ;; esac
T=${METER_DIR:?}
# The compiler each build script runs: it keeps the build's program
# (stdin, or each file of "build0 FILES -o OUT" with the std modules they
# use, a newline and the 0x1c separator, as scripts/build0.sh joins them)
# in $IG_OUT.tl and runs check0 on it.
cat > "$T/ig_cc.sh" << 'EOF'
#!/bin/sh
[ "${1:-}" = build0 ] || exit 2
shift; files=
while [ $# -gt 0 ]; do case $1 in -o) shift 2 ;; *) files="$files $1"; shift ;; esac; done
# shellcheck disable=SC2086
if [ -n "$files" ]; then for f in $(sh scripts/std.sh expand $files); do cat "$f"; printf '\n\034'; done; else cat; fi > "$IG_OUT.tl"
"$IG_TLC" check0 < "$IG_OUT.tl" > "$IG_OUT.out" 2>&1 || :
exit 1
EOF
chmod +x "$T/ig_cc.sh"
export IG_TLC="$tlc"
ig_build() { # name
    export IG_OUT="$T/ig_$1"
    case $1 in
        follow) sh scripts/node-follow/build.sh "$T/ig_cc.sh" "$T/ig_$1.bin" ;;
        follow_full) STATE_FILES=full sh scripts/node-follow/build.sh "$T/ig_cc.sh" "$T/ig_$1.bin" ;;
        full|xe) FULL_R3=1 STATE_FILES=$1 sh scripts/node-devnet/build-validator.sh "$T/ig_cc.sh" "$T/ig_$1.bin" ;;
        disk3) STATE_FILES=disk3 sh scripts/node-devnet/build-validator.sh "$T/ig_cc.sh" "$T/ig_$1.bin" ;;
        *) echo "input_growth: unknown build $1" ;;
    esac > "$T/ig_$1.log" 2>&1 || :
}
builds=${IG_BUILDS:-follow follow_full full xe disk3}
j=${BUILD_JOBS:-5}
k=0
for b in $builds; do
    ig_build "$b" &
    k=$((k + 1))
    [ "$k" -lt "$j" ] || { wait; k=0; }
done
wait
done_b=
for b in $builds; do
    if grep -q '^summary ' "$T/ig_$b.out" 2> /dev/null; then done_b="$done_b $b"; continue; fi
    if [ "$b" = disk3 ]; then
        echo "input_growth: disk3 skipped: its build gave check0 no program ($(grep -v '^$' "$T/ig_$b.log" 2> /dev/null | tail -n 1 | cut -c1-200))"
        continue
    fi
    echo "input_growth: check0 over the $b build gave no report: $(head -c 300 "$T/ig_$b.out" 2> /dev/null)" >&2
    exit 1
done
# per build: "FN BUILD KIND OFFSET" for each input-sized site (OFFSET: its
# line less its function's first) and each @mem_grow function (KIND
# mem_grow, OFFSET 0) in the @input reach, and "#reach BUILD N" (the
# functions the reach holds)
for b in $done_b; do
    # @mem_grow functions: the attribute is on the definition's line
    sed -n 's/^.*@mem_grow(.*fn \([A-Za-z_][A-Za-z0-9_]*\)[[:space:]]*(.*/\1/p' "$T/ig_$b.tl" | LC_ALL=C sort -u > "$T/ig_$b.grow"
    awk -v b="$b" -v gf="$T/ig_$b.grow" '
        FILENAME == gf { g[$1] = 1; next }
        /^fn / { fl[$2] = $4 }
        /^fn / && / run input/ { ir[$2] = 1; n++; if ($2 in g) print $2, b, "mem_grow", 0 }
        /^runalloc / && / size input$/ && ($2 in ir) { print $2, b, "direct", $4 - fl[$2] }
        /^lazy / && / size input$/ && ($2 in ir) { print $2, b, $6, $4 - fl[$2] }
        END { print "#reach", b, n + 0 }
    ' "$T/ig_$b.grow" "$T/ig_$b.out"
done > "$T/ig_rows"
reach=$(awk '$1 == "#reach" { printf "%s%s %s", s, $2, $3; s = ", " }' "$T/ig_rows")
grep -v '^#' "$T/ig_rows" | LC_ALL=C sort -u > "$T/ig_sites" || :
# one line a function: its file and the sites' lines there (the src-tl
# file, tests aside, holding its definition's line as the first build
# that reaches it compiled it), its builds, and its sites as KIND@LINE
awk '{ k = $1; if (!(k in bs)) { o[++n] = k; fb[k] = $2 } if (index(" " bs[k] " ", " " $2 " ") == 0) bs[k] = bs[k] " " $2; if (index(" " s[k] " ", " " $3 "@" $4 " ") == 0) s[k] = s[k] " " $3 "@" $4 }
     END { for (i = 1; i <= n; i++) print o[i], fb[o[i]], substr(bs[o[i]], 2) ";" s[o[i]] }' "$T/ig_sites" > "$T/ig_fns"
while read -r fn b0 rest; do
    l=$(awk -v f="$fn" '$1 == "fn" && $2 == f { print $4; exit }' "$T/ig_$b0.out")
    f=; d=0
    if [ -n "$l" ]; then
        sed -n "${l}p" "$T/ig_$b0.tl" > "$T/ig_def"
        fd=$(grep -rnxF -f "$T/ig_def" src-tl --include='*.tl' 2> /dev/null | grep -v '^src-tl/tests/' | LC_ALL=C sort | head -n 1 || :)
        f=${fd%%:*}; d=${fd#*:}; d=${d%%:*}
        case $d in ''|*[!0-9]*) d=0 ;; esac
    fi
    sites=$(echo "${rest#*;}" | tr ' ' '\n' | awk -F@ -v d="$d" 'NF == 2 { print $1 "@" ($2 + d) }' | LC_ALL=C sort -u -t@ -k2,2n | tr '\n' ' ')
    echo "input_growth ${f#src-tl/} $fn (${rest%%;*}; ${sites% })"
done < "$T/ig_fns" | LC_ALL=C sort
n=$(wc -l < "$T/ig_fns" | tr -d ' ')
echo "meter input_growth $n functions an @input entry reaches that allocate a size with no constant bound, or regrow under @mem_grow (input reach: $reach)"

#!/bin/sh
# Names the addresses of a node's fatal lines (tl0c/gen.tl t0_fatal_rt:
# every exit(N) with N != 0 of a TL_FATAL=1 build, which src-tl/node/
# sources.sh sets for the node's builds, says "fatal: code N at 0xS from
# 0xC" on stderr; S is the exit site, C the return address of the function
# that holds it: rt_fatal's or a halt helper's caller).
#
#   scripts/fatal-sym.sh BIN.syms [LOG...]   (stdin without LOG)
#
# BIN.syms is the same build's tlc build0 syms (TL_SYMS=1 next to the
# validator, scripts/harness/pack.sh's OUT.syms): each fatal line is printed
# with " (S fn+0xoff, from fn+0xoff)" after it, a cold block's code named
# "fn.cold"; every other line as it is.
set -eu
[ $# -ge 1 ] || { echo "usage: scripts/fatal-sym.sh BIN.syms [LOG...]" >&2; exit 2; }
syms=$1; shift
[ -r "$syms" ] || { echo "fatal-sym: cannot read $syms" >&2; exit 2; }
awk -v syms="$syms" '
function hex(s,   i, c, v) {
    v = 0; s = tolower(s); sub(/^0x/, "", s)
    for (i = 1; i <= length(s); i++) { c = index("0123456789abcdef", substr(s, i, 1)); if (c == 0) return -1; v = v * 16 + c - 1 }
    return v
}
function name(a,   lo, hi, m) {
    if (a < 0 || NS == 0 || a < A[1]) return "?"
    lo = 1; hi = NS
    while (lo < hi) { m = int((lo + hi + 1) / 2); if (A[m] <= a) lo = m; else hi = m - 1 }
    return sprintf("%s+0x%x", N[lo], a - A[lo])
}
BEGIN {
    while ((getline l < syms) > 0) {
        if (l ~ /^budget /) continue
        split(l, f, " "); if (f[2] == "") continue
        v = hex(f[1]); if (v < 0) continue
        NS++; A[NS] = v; N[NS] = f[2]
    }
    # insertion order is address order but for the cold lines, which follow
    # "_cold" in order; sort anyway (a few thousand lines)
    for (i = 2; i <= NS; i++) { a = A[i]; n = N[i]; j = i - 1; while (j >= 1 && A[j] > a) { A[j + 1] = A[j]; N[j + 1] = N[j]; j-- } A[j + 1] = a; N[j + 1] = n }
}
/fatal: code [0-9]+ at 0x[0-9a-f]+ from 0x[0-9a-f]+/ {
    s = $0; sub(/.*fatal: code [0-9]+ at /, "", s); c = s; sub(/ .*/, "", s); sub(/.* from /, "", c); sub(/[^0-9a-fx].*/, "", c)
    print $0 " (" name(hex(s)) ", from " name(hex(c)) ")"; next
}
{ print }
' "$@"

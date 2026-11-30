#!/bin/sh
# A configuration against a memory cap, from tlc mem0's bound (tl0c/mem.tl,
# docs/ARCHITECTURE.md "Memory bounds"): the bound's input terms (each
# @mem_input global's bytes per unit, "mem form" lines) at the given values,
# plus the data segment, code and stack, against CAP bytes.
#   scripts/mem-config.sh MEMFILE CAP NAME=VALUE ...
# (TL_V3_RT_MIB=N stands for disk3's four table capacities, below.)
# MEMFILE is tlc mem0's output for the build. Prints each term in bytes,
# largest first, then one verdict:
#   fits      the whole bound at these values is at most CAP (exit 0)
#   over      the input terms and the fixed parts alone are above CAP: the
#             configuration cannot be proven to fit (exit 1), the largest
#             term named
#   unproven  the input terms fit but the rest of the bound has no finite
#             value (exit 3)
# Mappings count (anonymous and shared); file mappings (page cache) do not;
# the arena counts at most its mapping's size. When the build has resident
# bounds ("mem resident form maps": a mapping with @mem_fill counted at its
# fill counter's capacity, not its size) the maps terms are those; each
# "mem fill" line's term prints beside them as "fill NAME BYTES (mapped
# BYTES)". A claimed global array (BSS) leaves the data segment ("mem
# resident ... data D") and its resident form joins the maps terms.
set -eu
[ $# -ge 2 ] || { echo "usage: scripts/mem-config.sh MEMFILE CAP NAME=VALUE ..." >&2; exit 2; }
m=$1; cap=$2; shift 2
# TL_V3_RT_MIB=N: disk3's table capacities as store/v3_rt.tl v3t_init
# derives them from its budget (1/8 to accounts at 240 bytes an entry, the
# rest to slots at 176; index cells the next power of two of twice the
# entries, in [2^20, 2^25] and [2^20, 2^28]; entries at most 3/4 of them,
# at most 2^24 and 2^27)
v3p2() { c=1024; i=0; while [ "$c" -lt "$1" ] && [ "$c" -lt "$2" ] && [ $i -lt 64 ]; do c=$((c * 2)); i=$((i + 1)); done; [ "$c" -gt "$2" ] && c=$2; echo "$c"; }
for a in "$@"; do
  case $a in TL_V3_RT_MIB=*)
    mib=${a#TL_V3_RT_MIB=}; [ "$mib" -ge 1 ] || mib=1; [ "$mib" -le 1048576 ] || mib=1048576
    b=$((mib * 1048576)); ab=$((b / 8 / 240)); sb=$((b / 8 * 7 / 176))
    ac=$(v3p2 $((ab * 2)) 33554432); sc=$(v3p2 $((sb * 2)) 268435456)
    [ "$ac" -ge 1048576 ] || ac=1048576; [ "$sc" -ge 1048576 ] || sc=1048576
    am=$((ac / 4 * 3)); [ "$am" -le 16777216 ] || am=16777216
    sm=$((sc / 4 * 3)); [ "$sm" -le 134217728 ] || sm=134217728
    set -- "$@" v3t_acap=$ac v3t_scap=$sc v3t_amaxn=$am v3t_smaxn=$sm ;;
  esac
done
awk -v cap="$cap" -v vals="$*" '
BEGIN { n = split(vals, a, " "); for (i = 1; i <= n; i++) { split(a[i], kv, "="); v[kv[1]] = kv[2] + 0 } }
/^mem bound / { for (i = 3; i < NF; i++) { if ($i == "data") d = $(i + 1); if ($i == "text") tx = $(i + 1); if ($i == "stack") st = $(i + 1); if ($i == "arena") ar = $(i + 1) } }
/^mem form / {
    k = $3; c[k] = $4
    for (i = 5; i + 3 <= NF; i += 4) {
        name = $(i + 3); co = $(i + 1)
        if (!(name in v)) { miss = miss " " name; continue }
        b = co * v[name]; t[k] += b; term[k " " name] = b
    }
}
/^mem resident [0-9u]/ { for (i = 3; i < NF; i++) if ($i == "data") rdata = $(i + 1) }
/^mem resident form maps / {
    res = 1; rc = $5
    for (i = 6; i + 3 <= NF; i += 4) {
        name = $(i + 3); co = $(i + 1)
        if (!(name in v)) { miss = miss " " name; continue }
        b = co * v[name]; rt += b; rterm["maps " name] = b
    }
}
/^mem fill / {
    fb = 0
    for (i = 1; i <= NF; i++) if ($i == "form") { fb = $(i + 1); for (j = i + 2; j + 3 <= NF; j += 4) { if (($(j + 3)) in v) fb += $(j + 1) * v[$(j + 3)] } }
    for (i = 1; i <= NF; i++) if ($i == "mapped") mp = $(i + 1)
    fill[$3] = fb; fmap[$3] = mp
}
END {
    if (miss != "") { print "mem-config: no value for" miss > "/dev/stderr"; exit 2 }
    if (res) {
        # the resident bound: its maps terms replace the mapped ones
        for (x in term) if (x ~ /^maps /) delete term[x]
        for (x in rterm) term[x] = rterm[x]
        t["maps"] = rt; c["maps"] = rc
        # claimed global arrays: out of the data segment, in the maps terms
        if (rdata != "") d = rdata
        for (x in fill) printf "fill %s %.0f (mapped %s)\n", x, fill[x], fmap[x]
    }
    fixed = d + tx + st
    printf "fixed %.0f (data %s, text %s, stack %s)\n", fixed, d, tx, st
    for (x in term) printf "term %s %.0f\n", x, term[x] | "sort -k4 -rn"
    close("sort -k4 -rn")
    arena = t["arena"]; if (c["arena"] != "unbounded") arena += c["arena"]; else arena = 17179869184
    if (arena > 17179869184) arena = 17179869184
    if (!("arena" in c)) arena = ar
    low = fixed + t["maps"]
    best = ""; bv = 0; for (x in term) if (x ~ /^maps / && term[x] > bv) { bv = term[x]; best = x }
    if (low > cap) { printf "over: the input terms and fixed parts are %.0f bytes, above %s; largest: %s %.0f\n", low, cap, best, bv; exit 1 }
    mc = c["maps"]; if (!("maps" in c)) mc = 0
    if (mc == "unbounded") { printf "unproven: the input terms and fixed parts are %.0f bytes, within %s; the rest of the bound has no finite value\n", low, cap; exit 3 }
    tot = low + mc + arena
    if (tot <= cap) { printf "fits: %.0f bytes within %s\n", tot, cap; exit 0 }
    printf "over: the bound is %.0f bytes, above %s; largest: %s %.0f\n", tot, cap, best, bv; exit 1
}' "$m"

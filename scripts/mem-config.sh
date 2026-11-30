#!/bin/sh
# A configuration against a memory cap, from tlc mem0's bound (tl0c/mem.tl,
# docs/ARCHITECTURE.md "Memory bounds"): the bound's input terms (each
# @mem_input global's bytes per unit, "mem form" lines) at the given values,
# plus the data segment, code and stack, against CAP bytes.
#   scripts/mem-config.sh MEMFILE CAP NAME=VALUE ...
# MEMFILE is tlc mem0's output for the build. Prints each term in bytes,
# largest first, then one verdict:
#   fits      the whole bound at these values is at most CAP (exit 0)
#   over      the input terms and the fixed parts alone are above CAP: the
#             configuration cannot be proven to fit (exit 1), the largest
#             term named
#   unproven  the input terms fit but the rest of the bound has no finite
#             value (exit 3)
# Mappings count (anonymous and shared); file mappings (page cache) do not;
# the arena counts at most its mapping's size.
set -eu
[ $# -ge 2 ] || { echo "usage: scripts/mem-config.sh MEMFILE CAP NAME=VALUE ..." >&2; exit 2; }
m=$1; cap=$2; shift 2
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
END {
    if (miss != "") { print "mem-config: no value for" miss > "/dev/stderr"; exit 2 }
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

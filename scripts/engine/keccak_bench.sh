#!/bin/sh
# keccak-256 per core at the state root's message sizes (docs/ENGINE.md 8,
# row "keccak-256 per core (32-532 B)"): src-tl/store/drivers/
# r3_keccak_bench.tl, single thread, at 32, 64, 100, 136, 200, 272, 400 and
# 532 bytes, in four modes:
#   ref1     store/mpt.tl's st_keccak256 one message at a time, generic
#            permutation (ct_keccak_f, keccak_use_generic)
#   refmany  crypto/keccak.tl's keccak256_many without the JIT (one at a
#            time through crypto's keccak256 on ct_keccak_f)
#   jit1     st_keccak256 one at a time on the generated code
#            (keccak_use_jit, as exec/pc_jit.tl enables it)
#   many     keccak256_many over batches of 4096 messages on the generated
#            code (8 messages per pass when cpuid has AVX-512)
# Each (mode, size) runs 250 ms three times (rep=1..3), one line each:
#   kbench mode= size= rep= n= ns_per_hash= perms_per_hash= ns_per_perm= mb_s=
# (perms_per_hash = ceil((size + 1) / 136)); then a table of the median of
# the repeats. Before timing the driver checks keccak256("") and
# keccak256("abc") against the published digests in both modes and
# keccak256_many against st_keccak256 at every size; it exits 1 on a
# mismatch.
#
# Usage: sh scripts/engine/keccak_bench.sh        (CPU=<n> pins to core n
#        with taskset; default: no pinning)
#
# Results only count from the bench box (m4-metal-large, EPYC 9254) with
# N >= 3 runs; numbers from any other machine are dev numbers.
set -eu
cd "$(dirname "$0")/../.."
T=$(mktemp -d "${TMPDIR:-/tmp}/keccak_bench.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
S=src-tl
sh scripts/build0.sh -o "$T/kb" $S/rt.tl $S/crypto/keccak.tl $S/crypto/keccak_f.tl \
    $S/crypto/jit_map.tl $S/crypto/x86_jit.tl $S/crypto/keccak_jit.tl $S/rlp.tl \
    $S/store/mpt.tl $S/store/drivers/r3_keccak_bench.tl
pin=
if [ -n "${CPU:-}" ]; then
    pin="taskset -c $CPU"
fi
echo "keccak_bench: $(grep -m1 'model name' /proc/cpuinfo | sed 's/.*: //') cpu=${CPU:-unpinned} commit=$(git rev-parse --short HEAD 2>/dev/null || echo ?)"
rc=0
$pin "$T/kb" > "$T/out" || rc=$?
cat "$T/out"
[ "$rc" -eq 0 ] || { echo "keccak_bench: FAIL (driver exit $rc)"; exit 1; }
echo
echo "median of reps (ns_per_hash, ns_per_perm, MB/s):"
printf '%-8s %5s %12s %12s %8s\n' mode size ns/hash ns/perm MB/s
# one row per (mode, size), in the driver's order
awk '
/^kbench mode=/ {
    for (i = 2; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
    k = v["mode"] " " v["size"]
    if (!(k in cnt)) { order[++nk] = k }
    c = ++cnt[k]; h[k, c] = v["ns_per_hash"]; p[k, c] = v["ns_per_perm"]; m[k, c] = v["mb_s"]
}
function med(a, k, n,    i, j, t, x) {
    for (i = 1; i <= n; i++) x[i] = a[k, i] + 0
    for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (x[j] < x[i]) { t = x[i]; x[i] = x[j]; x[j] = t }
    return (n % 2) ? x[(n + 1) / 2] : (x[n / 2] + x[n / 2 + 1]) / 2
}
END {
    for (i = 1; i <= nk; i++) {
        k = order[i]; split(k, ms, " "); n = cnt[k]
        printf "%-8s %5d %12.2f %12.2f %8d\n", ms[1], ms[2], med(h, k, n), med(p, k, n), med(m, k, n)
    }
}' "$T/out"

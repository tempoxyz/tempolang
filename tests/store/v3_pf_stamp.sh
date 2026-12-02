#!/bin/sh
# Forced-collision regression test for store/v3_pf.tl v3p_pg TOCTOU:
# bumps a page id colliding modulo V2_PSN (2^20) via v2_pc_bump inside
# v2d_read_batch between v3p_rdpages' cache hit and v3p_pg's recheck.
# Exits 86 deterministically on unpatched main; passes all 3 modes with the fix.
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
T=${TMPDIR:-/tmp}/tl-store-v3pf-stamp.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
S=src-tl/store
L="src-tl/rt.tl src-tl/lib/os.tl src-tl/lib/layout.tl src-tl/crypto/keccak.tl src-tl/crypto/keccak_f.tl src-tl/rlp.tl $S/mpt.tl $S/lines.tl $S/kv_rng.tl $S/simdisk.tl $S/mpt_mem.tl $S/pages.tl $S/v2_index.tl $S/v2.tl $S/v2_root.tl $S/v2_delta.tl $S/v2_wal.tl $S/v2_merge.tl $S/ndb_ck_none.tl $S/v2_nrun.tl $S/v2_sim.tl $S/v2_wal_sim.tl $S/uring.tl $S/v3_pf.tl $S/drivers/v3_pf_stamp.tl"
# shellcheck disable=SC2086
"$TLC" build0 $L -o "$T/stamp" || { echo "v3_pf_stamp build FAILED"; exit 1; }
fail=0
for m in 0 1 2; do
    out=$("$T/stamp" "$m" 2>&1); rc=$?
    if [ $rc -ne 0 ]; then
        echo "v3_pf_stamp FAIL mode=$m rc=$rc: $out"
        fail=1
    else
        echo "v3_pf_stamp $out"
    fi
done
[ $fail -eq 0 ] && echo "v3_pf_stamp: ok" || echo "v3_pf_stamp: FAILED"
exit $fail

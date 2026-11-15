#!/usr/bin/env bash
# Builds every SPF lane driver in src-tl/spf/drivers that tests/spf/run.sh,
# tests/spf/privacy/run.sh and src-tl/spf/drivers/trie_test.sh do not, so a change to a
# shared file (crypto, exec, the core) cannot break them silently, and runs the ones that
# need no outside input (zpc_t_core, zpc_t_tip20, zevm_smoke) to a clean exit.
#   tests/spf/drivers.sh          prints PASS/FAIL per driver; exits 1 on any failure
# Environment: TLC (default tests/spf/tlc.sh, the seed), OUT (default a fresh mktemp dir).
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
TLC=${TLC:-$root/tests/spf/tlc.sh}
OUT=${OUT:-$(mktemp -d /tmp/spf-drivers.XXXXXX)}
mkdir -p "$OUT"
D=src-tl/spf/drivers
export TLC
# NAME RUN(0/1) FILES...: build into $OUT/NAME, then run it when RUN is 1.
one() {
    local name=$1 run=$2; shift 2
    if ! "$TLC" build0 "$@" -o "$OUT/$name" > "$OUT/$name.log" 2>&1; then
        echo "FAIL $name: build: $(head -c 300 "$OUT/$name.log")"; return
    fi
    if [ "$run" = 1 ] && ! timeout 60 "$OUT/$name" > "$OUT/$name.out" 2>&1 < /dev/null; then
        echo "FAIL $name: exit $? $(tail -c 300 "$OUT/$name.out")"; return
    fi
    echo "PASS $name"
}
zpc=$(sed -n 's/^ZPC="\(.*\)"$/\1/p' $D/zpc_build.sh)
[ -n "$zpc" ] || { echo "FAIL drivers: no ZPC list in $D/zpc_build.sh"; exit 1; }
evm=$(tests/evm/files.sh)
{
    one zpc_t_core 1 $evm $zpc $D/zpc_stubs.tl $D/zpc_t_core.tl &
    one zpc_t_tip20 1 $evm $zpc $D/zpc_stubs.tl $D/zpc_t_tip20.tl &
    one zpc_t_script 0 $evm $zpc $D/zpc_t_script.tl &
    one zevm_smoke 1 $(ZTX=stub $D/zevm_files.sh $D/zevm_stubs.tl $D/zevm_smoke.tl) &
    one zevm_ztx_test 0 $evm src-tl/crypto/webauthn.tl src-tl/spf/ztx.tl $D/zevm_ztx_test.tl &
    one spf_t_stage 0 $(tests/spf/files.sh --rt $D/spf_t_stage.tl) &
    one zevm_dbg 0 $(tests/spf/files.sh --rt $D/zevm_dbg.tl) &
    one zevm_t_overlay 1 $(tests/spf/files.sh --stubs $D/zevm_t_overlay.tl) &
    wait
} > "$OUT/drivers.res"
sort "$OUT/drivers.res"
! grep -q '^FAIL' "$OUT/drivers.res"

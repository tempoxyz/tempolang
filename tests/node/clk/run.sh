#!/bin/sh
# The node's clock (src-tl/node/import.tl imp_now_us, imp_now_ns): CLOCK_MONOTONIC
# through the vDSO's clock_gettime, which imp_clk_init finds in the image the
# kernel maps (AT_SYSINFO_EHDR) and checks against the syscall. The offline
# builder's clk mode (drivers/node_build.tl nb_clk): 1,000,000 reads, each
# between two clock_gettime(2) reads, never outside them and never back (the
# us clock too); 100,000 of the syscall fallback the same; with the
# instruction counter, a vDSO read's instructions:u within IMP_VCK_INS, its
# @jit bound. It prints the ns a read of each takes on this machine.
# usage: tests/node/clk/run.sh <tlc>   (a stdin build0 like seed/tlc)
set -eu
TL0C=$1
export TL0C
cd "$(dirname "$0")/../../.."
W=$(mktemp -d "${TMPDIR:-/tmp}/clk.XXXXXX")
trap 'rm -rf "$W"' EXIT INT TERM
sh scripts/node-build/build.sh tests/crypto/tlc.sh "$W/node_build" > "$W/build.log" 2>&1 || { tail -n 3 "$W/build.log"; echo "clk: FAIL build"; exit 1; }
"$W/node_build" clk > "$W/out" || :
cat "$W/out"
grep -q '^clk ok ' "$W/out" || { echo "clk: FAIL"; exit 1; }

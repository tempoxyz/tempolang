#!/bin/sh
# tests/node/test_gate/run.sh: a node refuses canaries and injected faults
# outside the tests (node/import.tl imp_test_gate). Checks:
#   1. every TL_*CAN* knob (a canary by the knobs' naming, TL_*SCAN* aside)
#      that the node's sources read is in imp_tk_tab, the gate's table;
#   2. a validator (VAL, default the STATE_FILES=full one built here) with
#      a canary on and no TL_TEST_MODE exits 2 and names the knob, and
#      with TL_TEST_MODE=1, or with only production values of the
#      value-ruled knobs (TL_V3_PF=4, TL_PAR_TRUST=1), it starts past the
#      gate (any other exit, before or after it).
# usage: sh tests/node/test_gate/run.sh   (from anywhere; TL0C: the compiler,
# default seed/tlc; VAL: a validator ELF instead of building one)
set -u
cd "$(dirname "$0")/../../.."
TLC=${TL0C:-seed/tlc}
T=$(mktemp -d "${TMPDIR:-/tmp}/test_gate.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0
# 1. the table against the sources
tab=$(sed -n 's/^var imp_tk_tab: \[u8; [0-9]*\] = "\(.*\)";$/\1/p' src-tl/node/import.tl)
[ -n "$tab" ] || { echo "test_gate FAIL: no imp_tk_tab in src-tl/node/import.tl"; exit 1; }
n=0
for k in $(grep -rhoE '"TL_[A-Z0-9_]*CAN[A-Z0-9_]*="' src-tl/node src-tl/store src-tl/exec src-tl/xe src-tl/net src-tl/consensus src-tl/crypto --include=*.tl --exclude-dir=drivers | tr -d '"' | grep -v 'SCAN' | sort -u); do
  n=$((n + 1))
  case "|$tab" in *"|$k"[nt29]"|"*) ;; *) echo "test_gate FAIL: $k is read by the node's sources but not in imp_tk_tab"; fail=1 ;; esac
done
[ "$n" -gt 10 ] || { echo "test_gate FAIL: only $n canary knobs found in the sources"; fail=1; }
# 2. a validator
V=${VAL:-}
if [ -z "$V" ]; then
  V=$T/val
  TMPDIR=$T sh scripts/node-devnet/build-validator.sh "$TLC" "$V" > "$T/build.log" 2>&1 || { echo "test_gate FAIL: validator build"; tail -n 3 "$T/build.log"; exit 1; }
fi
D=tests/node/pipe_devnet
zcat $D/genesis.json.gz > "$T/gen.json"
SK=54743dc5e24d2a413b159584c1226df6eccfc4caa8cd7b63c7cb56ff66cd60b5
run() { # env..., then: the exit status, stderr in $T/e
  env -u TL_TEST_MODE "$@" timeout 20 "$V" 8297 $SK $D/signing.share "$T/gen.json" 1 < /dev/null > "$T/o" 2> "$T/e"
}
run TL_D3C_CAN=1 TL_V3_PF=9; rc=$?
if [ $rc -ne 2 ] || ! grep -q 'test knob TL_D3C_CAN=1' "$T/e" || ! grep -q 'test knob TL_V3_PF=9' "$T/e"; then
  echo "test_gate FAIL: canaries without TL_TEST_MODE: exit $rc"; head -n 5 "$T/e"; fail=1
fi
run TL_PAR_TRUST=3; rc=$?
[ $rc -eq 2 ] || { echo "test_gate FAIL: TL_PAR_TRUST=3 without TL_TEST_MODE: exit $rc"; fail=1; }
run TL_D3C_CAN=1 TL_V3_PF=9 TL_TEST_MODE=1; rc=$?
if [ $rc -eq 2 ] || grep -q 'test knob' "$T/e"; then echo "test_gate FAIL: TL_TEST_MODE=1 refused: exit $rc"; fail=1; fi
run TL_V3_PF=4 TL_PAR_TRUST=1 TL_D3C_CAN=0; rc=$?
if [ $rc -eq 2 ] || grep -q 'test knob' "$T/e"; then echo "test_gate FAIL: production values refused: exit $rc"; fail=1; fi
[ $fail -eq 0 ] || exit 1
echo "test_gate: ok ($n canary knobs in the table)"

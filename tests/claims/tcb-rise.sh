#!/bin/sh
# scripts/claims.sh --tcb-rise, the trusted base's rise rule: a rise in
# claims_tcb_lines alone fails; a rise with claims_validated or
# claims_proved up passes; a flat or falling trusted base passes; a base
# the clone lacks is skipped. Run by GROUP=core (scripts/test.sh).
#
#   tests/claims/tcb-rise.sh
#
# Exit 0 when every case gives its verdict.
set -u
cd "$(dirname "$0")/../.."
T=$(mktemp -d "${TMPDIR:-/tmp}/claims-rise-test.XXXXXX")
trap 'rm -rf "$T"' EXIT INT TERM
# meters FILE TCB VALIDATED PROVED: a --meter output with those values
meters() {
    printf 'claims: test\nmeter claims_proved %s rows proved\nmeter claims_validated %s functions\nmeter claims_tcb_lines %s lines\nmeter claims_x86_model_lines 536 lines\n' "$4" "$3" "$2" > "$1"
}
ok=0 n=0
# case NAME WANT(pass|fail) BASE_TCB BASE_V BASE_P HEAD_TCB HEAD_V HEAD_P
case1() {
    n=$((n + 1))
    meters "$T/b" "$3" "$4" "$5"; meters "$T/h" "$6" "$7" "$8"
    if CLAIMS_BASE_METER="$T/b" CLAIMS_HEAD_METER="$T/h" sh scripts/claims.sh --tcb-rise > "$T/out" 2>&1; then got=pass; else got=fail; fi
    if [ "$got" = "$2" ]; then ok=$((ok + 1)); echo "claims tcb-rise: $1: $got"; else echo "claims tcb-rise: FAIL $1: $got, want $2: $(cat "$T/out")"; fi
}
case1 "tcb rise alone" fail 100 5 3 101 5 3
case1 "tcb rise, validated and proved down" fail 100 5 3 120 4 2
case1 "tcb rise with validated up" pass 100 5 3 120 6 3
case1 "tcb rise with proved up" pass 100 5 3 120 5 4
case1 "tcb flat" pass 100 5 3 100 5 3
case1 "tcb down" pass 100 5 3 90 4 2
# the real measurement against this commit itself (flat), and a base the clone lacks
n=$((n + 1))
if git rev-parse -q --verify HEAD > /dev/null 2>&1; then
    # measured both sides (the verdict depends on this tree's own edits)
    CLAIMS_BASE=HEAD sh scripts/claims.sh --tcb-rise > "$T/out" 2>&1
    if grep -q 'claims_tcb_lines [0-9]* -> [0-9]*, claims_validated [0-9]* -> [0-9]*, claims_proved [0-9]* -> [0-9]*, against HEAD' "$T/out"; then ok=$((ok + 1)); echo "claims tcb-rise: against HEAD: measured"; else echo "claims tcb-rise: FAIL against HEAD: $(cat "$T/out")"; fi
else
    ok=$((ok + 1)); echo "claims tcb-rise: against HEAD: not a git clone, skipped"
fi
n=$((n + 1))
if CLAIMS_BASE=0000000000000000000000000000000000000000 sh scripts/claims.sh --tcb-rise > "$T/out" 2>&1 && grep -q 'tcb-rise: skipped' "$T/out"; then ok=$((ok + 1)); echo "claims tcb-rise: missing base: skipped"; else echo "claims tcb-rise: FAIL missing base: $(cat "$T/out")"; fi
echo "claims tcb-rise: $ok of $n cases right"
[ $ok = $n ]

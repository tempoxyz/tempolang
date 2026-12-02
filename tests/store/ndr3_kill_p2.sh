#!/bin/sh
# SIGKILL of the ndb_r3 relay while main r3 waits in phase 2
# (src-tl/tests/ndr3_kill_p2.tl): must return an error, never deadlock.
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
T=${TMPDIR:-/tmp}/tl-store-ndr3-kill-p2.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
# shellcheck disable=SC2046
"$TLC" build0 $(bash scripts/list.sh src-tl/tests/ndr3_kill_p2.files | sed 's|^|src-tl/|') -o "$T/ndr3_kill_p2" >/dev/null || { echo "ndr3_kill_p2 build FAILED"; exit 1; }
out=$(timeout 10 "$T/ndr3_kill_p2" 2>&1); rc=$?
echo "$out"
if [ $rc -eq 124 ]; then
    echo "ndr3_kill_p2 FAILED: deadlocked in r3 phase 2 (timeout 10s)"
    exit 1
fi
[ $rc -eq 0 ] || { echo "ndr3_kill_p2 FAILED (rc=$rc)"; exit 1; }
echo "ndr3_kill_p2 PASS"

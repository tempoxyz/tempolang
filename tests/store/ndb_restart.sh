#!/bin/sh
# Post-restart execution, checkpoint, forked-reader, and reap regression test
# after an NDB WAL replay (src-tl/tests/ndb_restart.tl).
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
T=${TMPDIR:-/tmp}/tl-store-ndb-restart.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
# shellcheck disable=SC2046
"$TLC" build0 $(bash scripts/list.sh src-tl/tests/ndb_restart.files | sed 's|^|src-tl/|') -o "$T/ndb_restart" >/dev/null || { echo "ndb_restart build FAILED"; exit 1; }
out=$(timeout 60 "$T/ndb_restart" "$T/s.v2" 2>&1); rc=$?
echo "$out"
[ $rc -eq 0 ] || { echo "ndb_restart FAILED (rc=$rc)"; exit 1; }
echo "ndb_restart PASS"

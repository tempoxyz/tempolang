#!/bin/sh
# T11-scale (6M keys) scan-pause headroom and ndb_wipe regression test
# (src-tl/tests/ndb_scale.tl).
set -u
cd "$(dirname "$0")/../.."
TLC=${TLC:-tests/store/tlc}
T=${TMPDIR:-/tmp}/tl-store-ndb-scale.$$
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT
# shellcheck disable=SC2046
"$TLC" build0 $(bash scripts/list.sh src-tl/tests/ndb_scale.files | sed 's|^|src-tl/|') -o "$T/ndb_scale" >/dev/null || { echo "ndb_scale build FAILED"; exit 1; }
out=$(timeout 120 "$T/ndb_scale" 2>&1); rc=$?
echo "$out"
[ $rc -eq 0 ] || { echo "ndb_scale FAILED (rc=$rc)"; exit 1; }
echo "ndb_scale PASS"

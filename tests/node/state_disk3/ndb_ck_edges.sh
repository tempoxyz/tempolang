#!/usr/bin/env bash
# Regression tests for P1-1 checkpoint edge cases:
#   1. Inline merges (TL_D3_MERGE_CONC=0) checkpoint at the default TL_NDB_CK=8.
#   2. A checkpoint write I/O error (EISDIR on the next slot .ndbc0) fails the
#      merge flip instead of being swallowed.
set -euo pipefail
cd "$(dirname "$0")/../../.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
ok() { echo "ok   $1"; PASS=$((PASS + 1)); }
bad() { echo "FAIL $1"; FAIL=$((FAIL + 1)); }
S3=${S3:-$W/s3}; DT2=${DT2:-$W/dt2}
[ -x "$S3" ] || nice sh tests/node/state_disk/build.sh disk3 "$S3" > /dev/null
[ -x "$DT2" ] || V2=1 nice sh scripts/harness/build-datadir.sh "$DT2" > /dev/null
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 600 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d1.bin" 200 3
TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$DT2" import "$W/base.v2" "$W/d1.bin" < "$W/g.lines" > /dev/null

Y="TL_D3_NDB=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1"

# Leg 1: inline merge (TL_D3_MERGE_CONC=0) at default TL_NDB_CK=8
cp --sparse=always "$W/base.v2" "$W/i.v2"
# shellcheck disable=SC2086
env $Y TL_D3_MERGE_K=1 TL_D3_MERGE_CONC=0 "$S3" 160 1 0 16 "$W/i.v2" 1 1 200 < "$W/g.lines" > "$W/i1.out" 2>&1 || bad "inline merge run exit $?"
# shellcheck disable=SC2086
env $Y TL_D3_MERGE_K=1 TL_D3_MERGE_CONC=0 "$S3" 10 99 0 16 "$W/i.v2" 1 < "$W/g.lines" > "$W/i2.out" 2>&1 || bad "inline merge reopen exit $?"
cg=$(sed -n 's/^state_disk3: ndb loaded checkpoint \([0-9]*\) .*/\1/p' "$W/i2.out" | head -1)
if [ "${cg:-0}" -ge 3 ]; then
  ok "ndb inline merge checkpoints at default TL_NDB_CK=8 (generation $cg)"
else
  bad "ndb inline merge did not checkpoint at default TL_NDB_CK=8 (generation ${cg:-none})"
fi

# Leg 2: checkpoint write I/O error must not be swallowed
cp --sparse=always "$W/base.v2" "$W/e.v2"
# Initial run creates gen 1 (.ndbc1) so the store is migrated to NDB
# shellcheck disable=SC2086
env $Y TL_D3_MERGE_K=100 "$S3" 5 1 0 16 "$W/e.v2" 1 1 200 < "$W/g.lines" > "$W/e0.out" 2>&1 || bad "err setup run exit $?"
# Point the next checkpoint slot (.ndbc0 for gen 2) at /dev/full: open(O_RDWR)
# and load succeed (using gen 1 from .ndbc1), while pwrite() returns -ENOSPC.
ln -sf /dev/full "$W/e.v2.ndbc0"
rc=0
# shellcheck disable=SC2086
env $Y TL_D3_MERGE_K=1 TL_NDB_CK=1 "$S3" 40 2 0 16 "$W/e.v2" 1 1 200 < "$W/g.lines" > "$W/e1.out" 2>&1 || rc=$?
if grep -q '^state_disk3: ndb loaded checkpoint 1 ' "$W/e1.out" && [ "$rc" != 0 ]; then
  ok "ndb checkpoint write ENOSPC failed the merge flip (exit $rc)"
elif ! grep -q '^state_disk3: ndb loaded checkpoint 1 ' "$W/e1.out"; then
  bad "ndb checkpoint write test failed before open (exit $rc): $(head -c 200 "$W/e1.out" | tr '\n' ' ')"
else
  bad "ndb checkpoint write ENOSPC was swallowed (exit 0)"
fi

echo "ndb_ck_edges: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

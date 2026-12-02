#!/usr/bin/env bash
# Regression test for r3 restarts under TL_D3_NDB=1:
#   - TL_D3X_SETTLE=stream with unmerged v2 layers (v3p_catchup stale root and
#     destructive ndr_wipe on V2_OP_WIPE)
#   - d3n_rebase with uncommitted wipes and TL_D3SF=1 live-feed writes
# Compares every block root and commit against STATE_FILES=full.
set -euo pipefail
cd "$(dirname "$0")/../../.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
ok() { echo "ok   $1"; PASS=$((PASS + 1)); }
bad() { echo "FAIL $1"; FAIL=$((FAIL + 1)); }
SF=${SF:-$W/sf}; S3=${S3:-$W/s3}; DT2=${DT2:-$W/dt2}
[ -x "$SF" ] || nice sh tests/node/state_disk/build.sh full "$SF" > /dev/null
[ -x "$S3" ] || nice sh tests/node/state_disk/build.sh disk3 "$S3" > /dev/null
[ -x "$DT2" ] || V2=1 nice sh scripts/harness/build-datadir.sh "$DT2" > /dev/null
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
cp "$W/d1.bin" "$W/d3.bin"
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d3.bin" 400 3
TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$DT2" import "$W/hp.v2" "$W/d3.bin" < "$W/g.lines" > /dev/null

cmp_runs() {
  if [ "$(grep -c '^[RC] ' "$2" || :)" -gt 0 ] && diff <(grep '^[GERC] ' "$2") <(grep '^[GERC] ' "$3") > "$W/diff"; then
    ok "$1: $(grep -c '^R ' "$2" || :) roots, $(grep -c '^C ' "$2" || :) commits alike"
  else
    bad "$1: full and disk3 differ: $(head -3 "$W/diff" | tr '\n' ' ')"
  fi
}

STEPS=${STEPS:-250}
X="TL_D3_NDB=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V2_RECHECK=1 TL_V3_RT_MIB=1 TL_D3_R3_XU=32"

for sm in "1 1" "2 2"; do
  read -r s m <<< "$sm"
  "$SF" "$STEPS" "$s" 0 16 "$W/d3.bin" 1 "$m" 400 < "$W/g.lines" > "$W/f.out" || bad "full seed $s mode $m exit $?"
  # Leg A: TL_D3X_SETTLE=stream with unmerged layers (K=32) and frequent r3 restarts (XU=32)
  cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
  rh=0
  # shellcheck disable=SC2086
  env $X TL_D3X_SETTLE=stream TL_D3_MERGE_K=32 "$S3" "$STEPS" "$s" 0 16 "$W/n.v2" 1 "$m" 400 < "$W/g.lines" > "$W/n.out" 2>&1 || rh=$?
  if [ "$rh" = 0 ]; then
    cmp_runs "ndb r3 restart stream (seed $s mode $m)" "$W/f.out" "$W/n.out"
  else
    bad "ndb r3 restart stream (seed $s mode $m): exit $rh: $(grep -m1 'state_disk3' "$W/n.out" || :)"
  fi
  # Leg B: TL_D3SF=1 + frequent r3 restarts (XU=32)
  cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
  rh=0
  # shellcheck disable=SC2086
  env $X TL_D3SF=1 TL_D3_MERGE_K=32 "$S3" "$STEPS" "$s" 0 16 "$W/n.v2" 1 "$m" 400 < "$W/g.lines" > "$W/n2.out" 2>&1 || rh=$?
  if [ "$rh" = 0 ]; then
    cmp_runs "ndb r3 restart d3sf (seed $s mode $m)" "$W/f.out" "$W/n2.out"
  else
    bad "ndb r3 restart d3sf (seed $s mode $m): exit $rh: $(grep -m1 'state_disk3' "$W/n2.out" || :)"
  fi
done
echo "ndb_r3_restart: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

#!/usr/bin/env bash
# Regression test for tl-datadir operations (node-input, db-state, regenesis)
# on a datadir whose superblock carries the NDB external-owner flag (P0-7).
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
G=tests/store/vectors/tempo_dev.json
sh src-tl/node/genesis.sh "$G" - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 300 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d1.bin" 100 3
DD="$W/dd"
TL_V2_PREIMAGES=1 TL_DATADIR_V2=1 TL_DATADIR_TOOL="$DT2" bash scripts/harness/tl-datadir init-from-binary-dump --chain "$G" --datadir "$DD" "$W/d1.bin" > "$W/imp.log" 2>&1
SF="$DD/tempolang/state.v2"
TL_D3_NDB=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1 "$S3" 30 1 0 16 "$SF" 1 1 100 < "$W/g.lines" > "$W/ndb.out" 2>&1
grep -q '^state_disk3: ndb on' "$W/ndb.out" || { bad "NDB did not start"; exit 1; }

if TL_DATADIR_V2=1 TL_DATADIR_TOOL="$DT2" bash scripts/harness/tl-datadir node-input --datadir "$DD" > "$W/ni.out" 2> "$W/ni.err"; then
  ok "tl-datadir node-input on NDB datadir"
else
  bad "tl-datadir node-input on NDB datadir: $(cat "$W/ni.err" | tr '\n' ' ')"
fi

if TL_DATADIR_V2=1 TL_DATADIR_TOOL="$DT2" bash scripts/harness/tl-datadir db-state --datadir "$DD" --chain "$G" state 0x4e4f4e4345000000000000000000000000000000 > "$W/ds.out" 2> "$W/ds.err"; then
  ok "tl-datadir db-state on NDB datadir"
else
  bad "tl-datadir db-state on NDB datadir: $(cat "$W/ds.err" | tr '\n' ' ')"
fi

if TL_DATADIR_V2=1 TL_DATADIR_TOOL="$DT2" bash scripts/harness/tl-datadir regenesis --chain "$G" --datadir "$DD" > "$W/rg.out" 2> "$W/rg.err"; then
  ok "tl-datadir regenesis on NDB datadir"
else
  bad "tl-datadir regenesis on NDB datadir: $(cat "$W/rg.err" | tr '\n' ' ')"
fi

echo "ndb_datadir: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

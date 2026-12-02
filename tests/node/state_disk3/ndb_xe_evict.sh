#!/usr/bin/env bash
# Regression test for P0-1: bk_state_sstore_zh / d3_slot_zh under TL_D3_NDB=1
# when x3_put_nonce zeros evicted NonceManager seen slots (z=0).
# Compares bk_state_sstore_zh against bk_state_sstore on the exact same evicted
# NDB slots and verifies all 100 deletes land in NDB and match the root.
set -euo pipefail
cd "$(dirname "$0")/../../.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
DT2=${DT2:-$W/dt2}
[ -x "$DT2" ] || V2=1 nice sh scripts/harness/build-datadir.sh "$DT2" > /dev/null
BIN="$W/s3_zh"
DRIVER=src-tl/tests/ndb_sstore_zh.tl nice sh tests/node/state_disk/build.sh disk3 "$BIN" > /dev/null
G=tests/store/vectors/tempo_dev.json
sh src-tl/node/genesis.sh "$G" - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 300 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$DT2" import "$W/base.v2" "$W/d1.bin" < "$W/g.lines" > /dev/null

X="TL_D3_NDB=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1"
cp --sparse=always "$W/base.v2" "$W/ref.v2"
cp --sparse=always "$W/base.v2" "$W/zh.v2"
rf=0; rz=0
env $X "$BIN" "$W/ref.v2" 0 > "$W/ref.out" 2>&1 || rf=$?
env $X "$BIN" "$W/zh.v2" 1 > "$W/zh.out" 2>&1 || rz=$?
if [ "$rf" != 0 ] || [ "$rz" != 0 ]; then
  echo "FAIL ndb_xe_evict: exit ref=$rf zh=$rz"
  echo "--- ref.out ---"; cat "$W/ref.out"
  echo "--- zh.out ---"; cat "$W/zh.out"
  exit 1
fi

r_ref=$(grep '^R 10 ' "$W/ref.out" | awk '{print $3}')
r_zh=$(grep '^R 10 ' "$W/zh.out" | awk '{print $3}')
ev_ref=$(grep '^EV ' "$W/ref.out")
ev_zh=$(grep '^EV ' "$W/zh.out")
echo "ref: R10=$r_ref $ev_ref"
echo "zh:  R10=$r_zh $ev_zh"
nz_zh=$(echo "$ev_zh" | awk '{print $4}')
if [ "$r_ref" != "$r_zh" ] || [ "${nz_zh:-1}" != 0 ]; then
  echo "FAIL ndb_xe_evict: bk_state_sstore_zh diverged from bk_state_sstore after eviction (nz=$nz_zh)"
  exit 1
fi
echo "ok   ndb_xe_evict: bk_state_sstore_zh matches bk_state_sstore after eviction (root=$r_zh, nz=0)"

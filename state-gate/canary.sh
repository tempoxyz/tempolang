#!/usr/bin/env bash
# usage: canary.sh TREE OUT ; counts stream canary catches over 8 seeds
set -uo pipefail
cd "$1"
W=$(mktemp -d); STEPS=300
export TL_D3_R3=0
sh tests/node/state_disk/build.sh full "$W/sf" > /dev/null
sh tests/node/state_disk/build.sh disk3 "$W/s3" > /dev/null
V2=1 sh scripts/harness/build-datadir.sh "$W/dt2" > /dev/null
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000; P1=0x20c0000000000000000000000000000000000001; FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$W/dt2" import "$W/a.v2" "$W/d1.bin" < "$W/g.lines" > /dev/null
for c in 1 2; do caught=0; for s in 1 2 3 4 5 6 7 8; do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"; rx=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3_R3_XU=64 TL_D3X_SLOW=2 TL_D3S_XCAN=$c TL_D3X_SETTLE=stream "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  if [ "$rx" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then caught=$((caught + 1)); fi
done; echo "canary $c stream caught $caught of 8"; done
rm -rf "$W"

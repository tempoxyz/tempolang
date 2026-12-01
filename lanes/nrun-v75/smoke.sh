#!/usr/bin/env bash
# smoke: X mstat lines of a disk3 stager run with the Nonce ring (outside the repo)
set -u
cd /home/hand/wt/merge-owner
W=/home/hand/wt/smoke; mkdir -p $W
[ -x $W/s3 ] || nice sh tests/node/state_disk/build.sh disk3 "$W/s3" > /dev/null
[ -x $W/dt2 ] || V2=1 nice sh scripts/harness/build-datadir.sh "$W/dt2" > /dev/null
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
RING=${RING:-400}
if [ ! -s $W/h$RING.v2 ]; then
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d1.bin" $RING 3
TL_V2_BUCKET=16 "$W/dt2" import "$W/h$RING.v2" "$W/d1.bin" < "$W/g.lines" > /dev/null
fi
cp --sparse=always "$W/h$RING.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
NS=${NS:-4000}
M=${M:-2}
env TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3X_LOG=1 "$@" "$W/s3" "$NS" 2 0 16 "$W/i.v2" 1 "$M" $RING < "$W/g.lines" > "$W/h.out" 2>&1; echo "exit $?"
grep -c '^X merge ' "$W/h.out"; grep -c '^X mstat ' "$W/h.out"
grep -m3 '^X mstat ' "$W/h.out"; grep -m2 '^X merge ' "$W/h.out"

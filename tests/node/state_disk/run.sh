#!/usr/bin/env bash
# tests/node/state_disk/run.sh: STATE_FILES=disk (node/state_disk.tl) against
# STATE_FILES=full on the same datadir v1 store. drivers/node_state_disk.tl
# runs node_state_full's overlay workload (random blocks on random parents,
# nested checkpoints and reverts, seals, aborts, drops, finality commits,
# stacked blocks, a 1,048,576-write block) plus reads folded into a checksum
# and destroys, built once per mode; every root check and commit line must
# be the same in both, and in disk mode the store's own root after every
# commit must be the head's.
# Restart: the disk run's store, reopened, must start at its last commit's
# root, and a second workload on it must match full mode walking the same
# committed store into memory.
# Usage: bash tests/node/state_disk/run.sh [seeds (default 4)] [steps (default 400)]
set -euo pipefail
cd "$(dirname "$0")/../../.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
SEEDS=${1:-4}
STEPS=${2:-400}
PASS=0
FAIL=0
ok() { echo "ok   $1"; PASS=$((PASS + 1)); }
bad() { echo "FAIL $1"; FAIL=$((FAIL + 1)); }

nice sh tests/node/state_disk/build.sh full "$W/sf"
nice sh tests/node/state_disk/build.sh disk "$W/sd"
nice sh scripts/harness/build-datadir.sh "$W/dt"
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
"$W/dt" init "$W/a.kv" < "$W/g.lines" > /dev/null
"$W/dt" import "$W/a.kv" "$W/d1.bin" < "$W/g.lines" > "$W/imp.out"
ROOT=$(sed -n 's/.* root=0x\([0-9a-f]*\).*/\1/p' "$W/imp.out" | head -1)

# lines both modes must print alike: G (start root), R (root checks), C (commits)
cmp_runs() { # tag full.out disk.out
  if [ "$(grep -c '^[RC] ' "$2")" -gt 0 ] && diff <(grep '^[GRC] ' "$2") <(grep '^[GRC] ' "$3") > "$W/diff"; then
    ok "$1: $(grep -c '^R ' "$2") roots, $(grep -c '^C ' "$2") commits alike"
  else
    bad "$1: full and disk differ: $(head -3 "$W/diff" | tr '\n' ' ')"
  fi
}
for s in $(seq 1 "$SEEDS"); do
  cp --sparse=always "$W/a.kv" "$W/b.kv"
  rf=0; rd=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  "$W/sd" "$STEPS" "$s" 0 16 "$W/b.kv" 1 < "$W/g.lines" > "$W/d.out" || rd=$?
  if [ "$rf/$rd" = 0/0 ]; then ok "seed $s: both runs pass their own checks"; else bad "seed $s: exit full=$rf disk=$rd"; fi
  [ "$(sed -n 's/^G //p' "$W/d.out")" = "$ROOT" ] && ok "seed $s: disk start root = store root" || bad "seed $s: disk start root"
  cmp_runs "seed $s" "$W/f.out" "$W/d.out"
done

# the store is the state: an account only in the run genesis (alloc lines
# before the F line) must not be in it; a store account must
X=0x1111111111111111111111111111111111111111
{ cat "$W/g.lines"
  echo "A $X 00000000000000000000000000000000000000000000000000000000000f4240 3 0x6001"
  echo "S $X 0x0000000000000000000000000000000000000000000000000000000000000001 0x0000000000000000000000000000000000000000000000000000000000000007"
} > "$W/g2.lines"
cp --sparse=always "$W/a.kv" "$W/e.kv"
"$W/sd" 20 1 0 16 "$W/e.kv" 1 < "$W/g2.lines" > "$W/e.out" || :
[ "$(grep '^E ' "$W/e.out")" = "E 0 0" ] && [ "$(sed -n 's/^G //p' "$W/e.out")" = "$ROOT" ] \
  && ok "run-genesis-only account not in disk state, start root = store root" || bad "run-genesis-only account leaked: $(grep '^[GE] ' "$W/e.out" | tr '\n' ' ')"
cp --sparse=always "$W/a.kv" "$W/e.kv"
"$W/sd" 20 1 0 16 "$W/e.kv" 1 < "$W/g.lines" > "$W/e.out" || :
[ "$(grep '^E ' "$W/e.out")" = "E 1 1" ] && ok "a store account is in disk state (from the store)" || bad "store account: $(grep '^E ' "$W/e.out")"

# restart: the last disk run's store holds its last commit
LAST=$(grep '^C ' "$W/d.out" | tail -1 | awk '{ print $3 }')
cp --sparse=always "$W/b.kv" "$W/c.kv"
r1=0; r2=0
"$W/sf" "$STEPS" 99 0 16 "$W/b.kv" 1 < "$W/g.lines" > "$W/f2.out" || r1=$?
"$W/sd" "$STEPS" 99 0 16 "$W/c.kv" 1 < "$W/g.lines" > "$W/d2.out" || r2=$?
[ "$(sed -n 's/^G //p' "$W/d2.out")" = "$LAST" ] && ok "restart: reopened store root = last commit" || bad "restart: reopened root $(sed -n 's/^G //p' "$W/d2.out") want $LAST"
[ "$(sed -n 's/^G //p' "$W/f2.out")" = "$LAST" ] && ok "restart: full mode walking the committed store = last commit" || bad "restart: full mode root"
if [ "$r1/$r2" = 0/0 ]; then ok "restart: both runs pass"; else bad "restart: exit full=$r1 disk=$r2"; fi
cmp_runs "restart" "$W/f2.out" "$W/d2.out"
echo "state_disk: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

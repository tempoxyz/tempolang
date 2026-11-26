#!/usr/bin/env bash
# tests/node/state_disk3/run.sh: STATE_FILES=disk3 (node/state_disk3.tl,
# the backend at layer 2 over the record table store/v3_rt.tl and datadir
# v2; docs/engine/disk3.md) against STATE_FILES=full, as
# tests/node/state_disk3/run.sh does for disk3. One genesis and dump
# imported twice: into a datadir v1 store (full mode walks it into its
# tables) and a datadir v2 store (disk3 opens it), with slot preimages and
# without; both start at the same root. Then drivers/node_state_disk.tl's
# overlay workload (random blocks on random parents, checkpoints and
# reverts, seals, aborts, drops, finality commits, destroys, has_storage
# and exists reads, 48 pipelined blocks, stacked blocks, a 1,048,576-write
# block) per seed: every G, E, R (root) and C (commit) line alike, and in
# disk3 the store's own root after every commit the head's, and at least 40
# of the 48 pipelined blocks finalized from their kept roots (one root per
# block).
# Restart: disk3's store, reopened, starts at its last commit's root; the
# v1 disk node with the same seed reaches the same commits, and a second
# workload on each reopened store is alike.
# Kills: each seed's disk3 run, on a fresh copy, killed (SIGKILL) early and
# later; the reopened store starts at the import's root, one of the seed's
# commits or a sealed block below one, and passes a second workload.
# Eviction: with a 1 MiB record budget (TL_V3_RT_MIB=1) the runs stay alike
# and the table evicts at least once.
# Without preimages: alike too (a destroy needs no raw slot keys in disk3;
# has_storage compares hashed keys), or a stop with exit 97, never anything
# else.
# Nonce: a store whose expiring-nonce precompile holds a ring that came
# round, the workload's check_and_mark, a 1 MiB budget: alike, and the
# ring and seen answers (node/state_disk3_hot.tl) each the store's.
# Usage: bash tests/node/state_disk3/run.sh [seeds (default 4)] [steps (default 400)]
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

nice sh tests/node/state_disk/build.sh full "$W/sf" > /dev/null
nice sh tests/node/state_disk/build.sh disk "$W/sd" > /dev/null
nice sh tests/node/state_disk/build.sh disk3 "$W/s3" > /dev/null
nice sh scripts/harness/build-datadir.sh "$W/dt" > /dev/null
V2=1 nice sh scripts/harness/build-datadir.sh "$W/dt2" > /dev/null
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
"$W/dt" import "$W/a.kv" "$W/d1.bin" < "$W/g.lines" > "$W/imp.out"
TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$W/dt2" import "$W/a.v2" "$W/d1.bin" < "$W/g.lines" > "$W/imp2.out"
TL_V2_BUCKET=16 "$W/dt2" import "$W/n.v2" "$W/d1.bin" < "$W/g.lines" > /dev/null
ROOT=$(sed -n 's/.* root=0x\([0-9a-f]*\).*/\1/p' "$W/imp.out" | head -1)
ROOT2=$(sed -n 's/.* root=0x\([0-9a-f]*\).*/\1/p' "$W/imp2.out" | head -1)
[ -n "$ROOT" ] && [ "$ROOT" = "$ROOT2" ] && ok "v1 and v2 imports: the same root" || bad "imports: v1 $ROOT v2 $ROOT2"

cmp_runs() { # tag full.out disk.out
  if [ "$(grep -c '^[RC] ' "$2")" -gt 0 ] && diff <(grep '^[GERC] ' "$2") <(grep '^[GERC] ' "$3") > "$W/diff"; then
    ok "$1: $(grep -c '^R ' "$2") roots, $(grep -c '^C ' "$2") commits alike"
  else
    bad "$1: full and disk3 differ: $(head -3 "$W/diff" | tr '\n' ' ')"
  fi
}
for s in $(seq 1 "$SEEDS"); do
  cp --sparse=always "$W/a.v2" "$W/b.v2"
  rf=0; rd=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  "$W/s3" "$STEPS" "$s" 0 16 "$W/b.v2" 1 < "$W/g.lines" > "$W/d.out" || rd=$?
  if [ "$rf/$rd" = 0/0 ]; then ok "seed $s: both runs pass their own checks"; else bad "seed $s: exit full=$rf disk3=$rd"; fi
  [ "$(sed -n 's/^G //p' "$W/d.out")" = "$ROOT" ] && ok "seed $s: disk3 start root = store root" || bad "seed $s: disk3 start root"
  cmp_runs "seed $s" "$W/f.out" "$W/d.out"
  # one root per block: the pipeline phase's blocks finalized from the
  # batch v2 kept when they were sealed (all 48 in every seed run)
  k=$(sed -n 's/^K //p' "$W/d.out")
  [ -n "$k" ] && [ "$k" -ge 40 ] && ok "seed $s: $k of 48 pipelined blocks finalized from kept roots" || bad "seed $s: kept-root finalizations $k"
  # kills: the same run on a fresh copy (no WAL yet), killed with SIGKILL
  # once early (before its first merge, as a node stopped after a few
  # blocks) and once later; reopened, the store starts at the import's
  # root or one of this seed's commits and a second workload passes
  for ms in $(( (s * 397) % 250 + 40 )) $(( (s * 211) % 500 + 450 )); do
    cp --sparse=always "$W/a.v2" "$W/k.v2"; rm -f "$W/k.v2.wal"
    "$W/s3" "$STEPS" "$s" 0 16 "$W/k.v2" 1 < "$W/g.lines" > /dev/null 2>&1 & kp=$!
    sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
    rk=0
    "$W/s3" "$STEPS" 99 0 16 "$W/k.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
    g=$(sed -n 's/^G //p' "$W/k.out")
    # disk3 finalizes each block of a committed path on its own, so a kill
    # between them leaves the store at a sealed block's root (an R Z or R z
    # line) below the commit's
    if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$ROOT" ] || grep -q "^C [0-9]* $g\$" "$W/f.out" || grep -q "^R [Zz] [0-9]* $g " "$W/f.out"; }; then
      ok "seed $s: killed at $ms ms, reopened at a commit and passes"
    else bad "seed $s: killed at $ms ms, reopen exit $rk root $g: $(head -c 200 "$W/k.out" | tr '\n' ' ')"; fi
  done
done

# eviction (store/v3_rt.tl v3t_evict, at commits over the budget): with a
# 1 MiB budget the runs stay alike, and each seed evicts at least once
for s in 1 2; do
  cp --sparse=always "$W/a.v2" "$W/e.v2"; rm -f "$W/e.v2.wal"
  rf=0; re=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  TL_V3_RT_MIB=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/e.v2" 1 < "$W/g.lines" > "$W/e.out" || re=$?
  ne=$(grep -c '^state_disk3: evicted ' "$W/e.out" || :)
  if [ "$rf/$re" = 0/0 ] && [ "$ne" -ge 1 ]; then cmp_runs "evict seed $s ($ne evictions)" "$W/f.out" "$W/e.out"
  else bad "evict seed $s: exit full=$rf disk3=$re, $ne evictions"; fi
done

# restart: the last disk3 run's store holds its last commit; the v1 disk
# node with that seed commits the same blocks into a v1 copy
LAST=$(grep '^C ' "$W/d.out" | tail -1 | awk '{ print $3 }')
cp --sparse=always "$W/a.kv" "$W/b.kv"
"$W/sd" "$STEPS" "$SEEDS" 0 16 "$W/b.kv" 1 < "$W/g.lines" > "$W/d1.out" || :
[ "$(grep '^C ' "$W/d1.out" | tail -1 | awk '{ print $3 }')" = "$LAST" ] && ok "restart: v1 disk run reaches the same last commit" || bad "restart: v1 disk run's last commit differs"
r1=0; r2=0
"$W/sf" "$STEPS" 99 0 16 "$W/b.kv" 1 < "$W/g.lines" > "$W/f2.out" || r1=$?
"$W/s3" "$STEPS" 99 0 16 "$W/b.v2" 1 < "$W/g.lines" > "$W/d2.out" || r2=$?
[ "$(sed -n 's/^G //p' "$W/d2.out")" = "$LAST" ] && ok "restart: reopened v2 store root = last commit" || bad "restart: reopened root $(sed -n 's/^G //p' "$W/d2.out") want $LAST"
if [ "$r1/$r2" = 0/0 ]; then ok "restart: both runs pass"; else bad "restart: exit full=$r1 disk3=$r2"; fi
cmp_runs "restart" "$W/f2.out" "$W/d2.out"

# no preimages: alike, or exit 97 at a storage check that needs them
for s in 1 2; do
  cp --sparse=always "$W/n.v2" "$W/c.v2"
  rf=0; rn=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  "$W/s3" "$STEPS" "$s" 0 16 "$W/c.v2" 1 < "$W/g.lines" > "$W/n.out" || rn=$?
  if [ "$rn" = 97 ] && grep -q '^state_disk3: a storage check needs slot preimages' "$W/n.out"; then
    # every line before the stop is full mode's
    k=$(grep -c '^[GRC] ' "$W/n.out" || :)
    if diff <(grep '^[GERC] ' "$W/n.out") <(grep '^[GERC] ' "$W/f.out" | head -n "$k") > /dev/null; then
      ok "no preimages seed $s: stops at a storage check (exit 97) after $k alike lines"
    else bad "no preimages seed $s: differs before the stop"; fi
  elif [ "$rf/$rn" = 0/0 ]; then cmp_runs "no preimages seed $s" "$W/f.out" "$W/n.out"
  else bad "no preimages seed $s: exit full=$rf disk3=$rn"; fi
done
# the expiring-nonce ring and seen set (node/state_disk3_hot.tl): a store
# whose Nonce precompile holds a ring that came round (nonce_dump.py: 400
# hashes, their seen slots, the pointer at 0), the workload's
# check_and_mark in a quarter of the blocks (the driver's nonce argument),
# a 1 MiB budget so committed ring and seen entries leave the table and
# their misses come back from the tables (synced before every eviction):
# alike, every answer equal to the store's (TL_D3H_CHECK=1, exit 75 on a
# difference), and both ring and seen answers given
cp "$W/d1.bin" "$W/d2.bin"
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d2.bin" 400 3
"$W/dt" import "$W/h.kv" "$W/d2.bin" < "$W/g.lines" > /dev/null
TL_V2_BUCKET=16 "$W/dt2" import "$W/h.v2" "$W/d2.bin" < "$W/g.lines" > /dev/null
NS=$((STEPS * 10))
for s in 1 3; do
  cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  rf=0; rh=0
  "$W/sf" "$NS" "$s" 0 16 "$W/h.kv" 1 1 400 < "$W/g.lines" > "$W/f.out" || rf=$?
  TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" "$s" 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" || rh=$?
  nl=$(grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1)
  ar=$(echo "$nl" | sed -n 's/.* answers ring\/seen\/absent \([0-9]*\) \([0-9]*\) .*/\1/p')
  as=$(echo "$nl" | sed -n 's/.* answers ring\/seen\/absent \([0-9]*\) \([0-9]*\) .*/\2/p')
  if [ "$rf/$rh" = 0/0 ] && [ "${ar:-0}" -ge 1 ] && [ "${as:-0}" -ge 1 ]; then cmp_runs "nonce seed $s (ring $ar, seen $as answers)" "$W/f.out" "$W/h.out"
  else bad "nonce seed $s: exit full=$rf disk3=$rh: $nl"; fi
done
# and with destroys of the precompile among the workload's (no chain makes
# one): a committed one drops the tables (off 12), alike before and after
for s in 2 4; do
  cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  rf=0; rh=0
  "$W/sf" "$NS" "$s" 0 16 "$W/h.kv" 1 2 400 < "$W/g.lines" > "$W/f.out" || rf=$?
  TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" "$s" 0 16 "$W/i.v2" 1 2 400 < "$W/g.lines" > "$W/h.out" || rh=$?
  if [ "$rf/$rh" = 0/0 ]; then cmp_runs "nonce seed $s with destroys ($(grep -c ' off 12' "$W/h.out" || :) off-12 lines)" "$W/f.out" "$W/h.out"
  else bad "nonce seed $s with destroys: exit full=$rf disk3=$rh: $(grep '^state_disk3: nonce' "$W/h.out" | tail -n 1)"; fi
done
echo "state_disk3: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

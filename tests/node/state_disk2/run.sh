#!/usr/bin/env bash
# tests/node/state_disk2/run.sh: STATE_FILES=disk2 (node/state_disk2.tl over
# datadir v2) against STATE_FILES=full, as tests/node/state_disk/run.sh does
# for disk. One genesis and dump imported twice: into a datadir v1 store
# (full mode walks it into the tables) and a datadir v2 store with slot
# preimages (disk2 opens it); both start at the same root. Then
# drivers/node_state_disk.tl's overlay workload (random blocks on random
# parents, checkpoints and reverts, seals, aborts, drops, finality commits,
# a 1,048,576-write block, reads folded into a checksum, destroys) per
# seed: every root check and commit line alike, and in disk2 the store's
# own root after every commit the head's. The workload ends with 48
# pipelined blocks (each built on the newest sealed one, the oldest
# committed once two are sealed): disk2 must finalize at least 40 of them
# from the root it kept when it built them (DISK_NODE.md 4.1).
# Restart: disk2's store, reopened, starts at its last commit's root; the
# v1 disk node run with the same seed reaches the same commits, and a
# second workload on each reopened store (full mode walking the v1 one,
# disk2 opening the v2 one) is alike.
# Kills: each seed's disk2 run, on a fresh copy, killed (SIGKILL) early,
# before its first merge, and later; the reopened store starts at the
# import's root or one of the seed's commits and passes a second workload.
# Eviction: with a 1 MiB record budget (TL_V2_CACHE_MIB) the runs stay
# alike and the tables are emptied at least once.
# Without preimages: a run either matches full mode or stops with exit 97
# (a destroy of a stored account with storage, which needs raw slot keys),
# never anything else.
# Pipelined (W3, node/state_disk2_pipe.tl, TL_PIPE=1): the driver's
# pipeline phase run as the pipelined validator runs it (each block's root
# deferred with the block open, the next block executed over it before the
# root is attached, the oldest finalized under the waiting layer, some
# pending blocks dropped and rebuilt, the sealer killed once), in full
# mode (a fake that roots at pp_st_defer) and in disk2: every R and C line
# alike, the sealer made most roots, and at least 30 of the 48 blocks
# finalized from their kept layers; with TL_PIPE unset disk2 refuses every
# deferral and the lines are alike too; a pipelined run killed (SIGKILL)
# and reopened starts at a commit. With a 1 MiB record budget the
# pipelined runs empty the tables at commits with the pending block above
# them, keeping what the kept layers, overlays and lists name
# (node/state_disk2_ev.tl sd2e_evict_pinned): every R and C line alike. On
# a datadir without slot preimages, with no destroys (they need raw slot
# keys), the pipelined run under that budget matches full mode: every
# storage check (EIP-7610) is answered from the store, the waiting layer's
# accounts (storage root unknown until the attach) and those the pins did
# not keep among them. PIPE_ONLY=1: only these.
# Usage: bash tests/node/state_disk2/run.sh [seeds (default 4)] [steps (default 400)]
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
nice sh tests/node/state_disk/build.sh disk2 "$W/s2"
nice sh scripts/harness/build-datadir.sh "$W/dt"
V2=1 nice sh scripts/harness/build-datadir.sh "$W/dt2"
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
"$W/dt" import "$W/a.kv" "$W/d1.bin" < "$W/g.lines" > "$W/imp.out"
TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$W/dt2" import "$W/a.v2" "$W/d1.bin" < "$W/g.lines" > "$W/imp2.out"
"$W/dt2" import "$W/n.v2" "$W/d1.bin" < "$W/g.lines" > /dev/null
ROOT=$(sed -n 's/.* root=0x\([0-9a-f]*\).*/\1/p' "$W/imp.out" | head -1)
ROOT2=$(sed -n 's/.* root=0x\([0-9a-f]*\).*/\1/p' "$W/imp2.out" | head -1)
[ -n "$ROOT" ] && [ "$ROOT" = "$ROOT2" ] && ok "v1 and v2 imports: the same root" || bad "imports: v1 $ROOT v2 $ROOT2"

cmp_runs() { # tag full.out disk.out
  if [ "$(grep -c '^[RC] ' "$2")" -gt 0 ] && diff <(grep '^[GRC] ' "$2") <(grep '^[GRC] ' "$3") > "$W/diff"; then
    ok "$1: $(grep -c '^R ' "$2") roots, $(grep -c '^C ' "$2") commits alike"
  else
    bad "$1: full and disk2 differ: $(head -3 "$W/diff" | tr '\n' ' ')"
  fi
}
pipe_runs() {
  for s in $(seq 1 "$SEEDS"); do
    cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
    rf=0; rp=0
    "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 0 0 1 < "$W/g.lines" > "$W/pf.out" || rf=$?
    TL_PIPE=1 "$W/s2" "$STEPS" "$s" 0 16 "$W/p.v2" 1 0 0 1 < "$W/g.lines" > "$W/pd.out" 2>&1 || rp=$?
    if [ "$rf/$rp" = 0/0 ]; then ok "pipe seed $s: both runs pass their own checks"; else bad "pipe seed $s: exit full=$rf disk2=$rp: $(grep '^M ' "$W/pd.out" | head -3 | tr '\n' ' ')"; fi
    cmp_runs "pipe seed $s" "$W/pf.out" "$W/pd.out"
    # P deferred sealer self early dropped kept-finals kept-drops rekeeps
    read -r _ pdef psl pself _ _ _ _ _ <<< "$(grep '^P ' "$W/pd.out" | head -1)"
    k=$(sed -n 's/^K //p' "$W/pd.out")
    if [ -n "${pdef:-}" ] && [ "$pdef" -ge 30 ] && [ "$psl" -ge $((pdef * 2 / 3)) ] && [ -n "$k" ] && [ "$k" -ge 30 ]; then
      ok "pipe seed $s: $pdef deferred, $psl rooted by the sealer, $pself here, $k of 48 finalized from kept layers"
    else bad "pipe seed $s: counters $(grep '^P ' "$W/pd.out") K $k"; fi
  done
  cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
  rp=0
  "$W/s2" "$STEPS" 1 0 16 "$W/p.v2" 1 0 0 1 < "$W/g.lines" > "$W/pn.out" 2>&1 || rp=$?
  "$W/sf" "$STEPS" 1 0 16 "$W/a.kv" 1 0 0 1 < "$W/g.lines" > "$W/pf.out" || :
  if [ "$rp" = 0 ] && ! grep -q '^Q [0-9]* [^3]' "$W/pn.out"; then cmp_runs "pipe off" "$W/pf.out" "$W/pn.out"; else bad "pipe off: exit $rp"; fi
  for s in 1 2; do
    cp --sparse=always "$W/a.v2" "$W/pe.v2"; rm -f "$W/pe.v2.wal"
    rf=0; re=0
    "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 0 0 1 < "$W/g.lines" > "$W/pf.out" || rf=$?
    TL_PIPE=1 TL_V2_CACHE_MIB=1 "$W/s2" "$STEPS" "$s" 0 16 "$W/pe.v2" 1 0 0 1 < "$W/g.lines" > "$W/pe.out" 2>&1 || re=$?
    np=$(grep -c '^state_disk2: pinned, kept ' "$W/pe.out" || :)
    if [ "$rf/$re" = 0/0 ] && [ "$np" -ge 1 ]; then cmp_runs "pipe evict seed $s ($np evictions with pins)" "$W/pf.out" "$W/pe.out"
    else bad "pipe evict seed $s: exit full=$rf disk2=$re, $np evictions with pins: $(grep -v '^[GRCKPQ] ' "$W/pe.out" | tail -2 | tr '\n' ' ')"; fi
  done
  for s in 1 2; do
    cp --sparse=always "$W/n.v2" "$W/pc.v2"; rm -f "$W/pc.v2.wal"
    rf=0; rn=0
    # no destroys (argument 10): every storage check answered without raw keys
    "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 0 0 1 1 < "$W/g.lines" > "$W/pf.out" || rf=$?
    TL_PIPE=1 TL_V2_CACHE_MIB=1 "$W/s2" "$STEPS" "$s" 0 16 "$W/pc.v2" 1 0 0 1 1 < "$W/g.lines" > "$W/pc.out" 2>&1 || rn=$?
    np=$(grep -c '^state_disk2: pinned, kept ' "$W/pc.out" || :)
    if [ "$rf/$rn" = 0/0 ]; then cmp_runs "pipe no preimages seed $s ($np evictions with pins)" "$W/pf.out" "$W/pc.out"
    else bad "pipe no preimages seed $s: exit full=$rf disk2=$rn: $(grep '^state_disk2: a' "$W/pc.out" | head -1)"; fi
  done
  for ms in 300 900; do
    cp --sparse=always "$W/a.v2" "$W/pk.v2"; rm -f "$W/pk.v2.wal"
    TL_PIPE=1 "$W/s2" "$STEPS" 2 0 16 "$W/pk.v2" 1 0 0 1 < "$W/g.lines" > /dev/null 2>&1 & kp=$!
    sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
    "$W/sf" "$STEPS" 2 0 16 "$W/a.kv" 1 0 0 1 < "$W/g.lines" > "$W/pf.out" || :
    rk=0
    TL_PIPE=1 "$W/s2" "$STEPS" 99 0 16 "$W/pk.v2" 1 0 0 1 < "$W/g.lines" > "$W/pk.out" 2>&1 || rk=$?
    g=$(sed -n 's/^G //p' "$W/pk.out")
    if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$ROOT" ] || grep -q "^C [0-9]* $g\$" "$W/pf.out"; }; then
      ok "pipe: killed at $ms ms, reopened at a commit and passes pipelined"
    else bad "pipe: killed at $ms ms, reopen exit $rk root $g"; fi
  done
}
if [ -n "${PIPE_ONLY:-}" ]; then
  pipe_runs
  echo "state_disk2: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
pipe_runs

for s in $(seq 1 "$SEEDS"); do
  cp --sparse=always "$W/a.v2" "$W/b.v2"
  rf=0; rd=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  "$W/s2" "$STEPS" "$s" 0 16 "$W/b.v2" 1 < "$W/g.lines" > "$W/d.out" || rd=$?
  if [ "$rf/$rd" = 0/0 ]; then ok "seed $s: both runs pass their own checks"; else bad "seed $s: exit full=$rf disk2=$rd"; fi
  [ "$(sed -n 's/^G //p' "$W/d.out")" = "$ROOT" ] && ok "seed $s: disk2 start root = store root" || bad "seed $s: disk2 start root"
  cmp_runs "seed $s" "$W/f.out" "$W/d.out"
  # one root per block: the pipeline phase's blocks finalized from their
  # kept roots (all but the first, which follows the random phase's)
  k=$(sed -n 's/^K //p' "$W/d.out")
  [ -n "$k" ] && [ "$k" -ge 40 ] && ok "seed $s: $k of 48 pipelined blocks finalized from kept roots" || bad "seed $s: kept-root finalizations $k"
  # kills: the same run on a fresh copy (no WAL yet), killed with SIGKILL
  # once early (before its first merge, as a node stopped after a few
  # blocks) and once later; reopened, the store starts at the import's
  # root or one of this seed's commits and a second workload passes
  for ms in $(( (s * 397) % 250 + 40 )) $(( (s * 211) % 500 + 450 )); do
    cp --sparse=always "$W/a.v2" "$W/k.v2"; rm -f "$W/k.v2.wal"
    "$W/s2" "$STEPS" "$s" 0 16 "$W/k.v2" 1 < "$W/g.lines" > /dev/null 2>&1 & kp=$!
    sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
    rk=0
    "$W/s2" "$STEPS" 99 0 16 "$W/k.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
    g=$(sed -n 's/^G //p' "$W/k.out")
    if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$ROOT" ] || grep -q "^C [0-9]* $g\$" "$W/f.out"; }; then
      ok "seed $s: killed at $ms ms, reopened at a commit and passes"
    else bad "seed $s: killed at $ms ms, reopen exit $rk root $g: $(head -c 200 "$W/k.out" | tr '\n' ' ')"; fi
  done
done

# eviction (node/state_disk2_ev.tl): a 1 MiB record budget empties the
# tables at every commit with nothing above the store's state; the runs
# stay alike, and each seed evicts at least once
for s in 1 2; do
  cp --sparse=always "$W/a.v2" "$W/e.v2"; rm -f "$W/e.v2.wal"
  rf=0; re=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  TL_V2_CACHE_MIB=1 "$W/s2" "$STEPS" "$s" 0 16 "$W/e.v2" 1 < "$W/g.lines" > "$W/e.out" || re=$?
  ne=$(grep -c '^state_disk2: evicted ' "$W/e.out" || :)
  if [ "$rf/$re" = 0/0 ] && [ "$ne" -ge 1 ]; then cmp_runs "evict seed $s ($ne evictions)" "$W/f.out" "$W/e.out"
  else bad "evict seed $s: exit full=$rf disk2=$re, $ne evictions"; fi
done

# restart: the last disk2 run's store holds its last commit; the v1 disk
# node with that seed commits the same blocks into a v1 copy
LAST=$(grep '^C ' "$W/d.out" | tail -1 | awk '{ print $3 }')
cp --sparse=always "$W/a.kv" "$W/b.kv"
"$W/sd" "$STEPS" "$SEEDS" 0 16 "$W/b.kv" 1 < "$W/g.lines" > "$W/d1.out" || :
[ "$(grep '^C ' "$W/d1.out" | tail -1 | awk '{ print $3 }')" = "$LAST" ] && ok "restart: v1 disk run reaches the same last commit" || bad "restart: v1 disk run's last commit differs"
r1=0; r2=0
"$W/sf" "$STEPS" 99 0 16 "$W/b.kv" 1 < "$W/g.lines" > "$W/f2.out" || r1=$?
"$W/s2" "$STEPS" 99 0 16 "$W/b.v2" 1 < "$W/g.lines" > "$W/d2.out" || r2=$?
[ "$(sed -n 's/^G //p' "$W/d2.out")" = "$LAST" ] && ok "restart: reopened v2 store root = last commit" || bad "restart: reopened root $(sed -n 's/^G //p' "$W/d2.out") want $LAST"
if [ "$r1/$r2" = 0/0 ]; then ok "restart: both runs pass"; else bad "restart: exit full=$r1 disk2=$r2"; fi
cmp_runs "restart" "$W/f2.out" "$W/d2.out"

# no preimages: alike, or exit 97 at a destroy that needs them
for s in 1 2; do
  cp --sparse=always "$W/n.v2" "$W/c.v2"
  rf=0; rn=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/a.kv" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  "$W/s2" "$STEPS" "$s" 0 16 "$W/c.v2" 1 < "$W/g.lines" > "$W/n.out" || rn=$?
  if [ "$rn" = 97 ] && grep -q '^state_disk2: a destroy needs slot preimages' "$W/n.out"; then
    # every line before the stop is full mode's
    k=$(grep -c '^[GRC] ' "$W/n.out" || :)
    if diff <(grep '^[GRC] ' "$W/n.out") <(grep '^[GRC] ' "$W/f.out" | head -n "$k") > /dev/null; then
      ok "no preimages seed $s: stops at a destroy (exit 97) after $k alike lines"
    else bad "no preimages seed $s: differs before the stop"; fi
  elif [ "$rf/$rn" = 0/0 ]; then cmp_runs "no preimages seed $s" "$W/f.out" "$W/n.out"
  else bad "no preimages seed $s: exit full=$rf disk2=$rn"; fi
done
echo "state_disk2: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

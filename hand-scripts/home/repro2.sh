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
# ring and seen answers (node/state_disk3_hot.tl) each the store's; with
# the feeder on, the entries it makes resident too, and its canary caught.
# Pipelined (W3, node/state_disk3_pipe.tl, TL_PIPE=1 with TL_D3_R3=1): the
# driver's pipeline phase as the pipelined validator runs it (each block's
# root deferred to r3's workers with the block open, the next block
# executed over it before the root is attached, the oldest finalized with
# the pending block above it, pending blocks dropped and rebuilt, roots out
# of turn over and at the pending block: the driver's stray argument) in
# full mode (the fake that roots at pp_st_defer) and in disk3, inline and
# at 1 and 4 workers: every G, E, R and C line alike, most blocks deferred,
# attached and kept at their attach, some settled early, and at least 30
# of the 48 finalized from their kept layers; with r3 restarts every
# finalization, merges every block (each checks its given root), a 1 MiB
# table budget, and with TL_D3_R3=0 (every deferral refused) alike too; a
# pipelined run killed (SIGKILL) and reopened starts at a commit; canaries
# (the keep at an attach staged with the open block shown; a root taken
# off by a bit) caught. PIPE_ONLY=1: only these.
# Usage: bash tests/node/state_disk3/run.sh [seeds (default 4)] [steps (default 400)]
set -euo pipefail
cd $HOME/wt/d3probe
W=$HOME/rw; rm -rf $W; mkdir -p $W

SEEDS=${1:-4}
STEPS=${2:-400}
# r3 roots by default (node/state_disk3_r3.tl; TL_D3_R3=0 roots through v2);
# the sections up to the r3 one run the v2 path (TL_D3_R3=0: kept layers,
# one root per block), the r3 section sets TL_D3_R3=1 itself, and one run
# without the knob must root through r3 and match
export TL_D3_R3=0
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
cp "$W/d1.bin" "$W/d2.bin"
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d2.bin" 400 3
"$W/dt" import "$W/h.kv" "$W/d2.bin" < "$W/g.lines" > /dev/null
TL_V2_BUCKET=16 "$W/dt2" import "$W/h.v2" "$W/d2.bin" < "$W/g.lines" > /dev/null
NS=$((STEPS * 10))

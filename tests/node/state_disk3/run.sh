#!/usr/bin/env bash
# tests/node/state_disk3/run.sh: STATE_FILES=disk3 (node/state_disk3.tl,
# the backend at layer 2 over the record table store/v3_rt.tl and datadir
# v2; docs/engine/disk3.md) against STATE_FILES=full. One genesis and
# dump: full mode loads the dump into its tables (prestate_bloat_file, as
# a v0 datadir's node does) and disk3 opens it imported into a datadir v2
# store, with slot preimages and without; both start at the same root.
# Then drivers/node_state_disk.tl's
# overlay workload (random blocks on random parents, checkpoints and
# reverts, seals, aborts, drops, finality commits, destroys, has_storage
# and exists reads, 48 pipelined blocks, stacked blocks, a 1,048,576-write
# block) per seed: every G, E, R (root) and C (commit) line alike, and in
# disk3 the store's own root after every commit the head's, and at least 40
# of the 48 pipelined blocks finalized from their kept roots (one root per
# block).
# Restart: disk3's store, reopened, starts at its last commit's root and
# a second workload passes the run's own checks.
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
# Split seen answers: a forked reader as the split mempool process reads
# noted seen slots while the owner commits, syncs and evicts: alike, every
# answer from the seen set the store's, an oracle for views older than the
# tables, both canaries (generation, epoch bound) caught.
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
# r3 restarted under the stager past its memory budget: see xrest_runs.
# XREST_ONLY=1: only these.
# Build child (W1, node/state_disk3_kid.tl): blocks built by forked children
# over the path preloaded and loaded by the validator, and watchers reading
# while it commits; see kid_runs. KID_ONLY=1: only these.
# Chunked write sets (W3, TL_D3_PWCH): the build child's write set streamed
# in chunks and loaded in order, alike with one write set; see chunk_runs.
# PWCH_ONLY=1: only these (KID_ONLY runs them too).
# Verifier workers (W1, node/state_disk3_par.tl): N forked workers reading
# through their base while the validator verifies and goes on, and
# persistent ones taking a hand per block; see par_runs. PAR_ONLY=1: only
# these.
# Worker selection's pool copy (W3, TL_D3_PWSEL, node/state_disk3_pwr.tl):
# drivers/node_d3q_rep.tl over node/mempool.tl, a validator's pool changed
# for 80 rounds (adds, drops, inclusions, expiry, classified entries with
# their senders, RESETs, the ring's slots reused past MP_N positions) and
# each round's difference applied by a forked worker: its pool the
# validator's every round; canary (a byte of one added hash changed in the
# diff) refused by the worker's checksum. PWSEL_ONLY=1: only these.
# Wrap (tests/node/state_disk3/wrap.sh): counters and ring offsets driven
# past their wrap with small sizes, at the end.
# The shared index's banks (store/v2.tl v2sx_*): see sx_runs. SX_ONLY=1:
# only these.
# The Nonce precompile's storage as one packed run (TL_V2_NRUN 0, 1):
# see nrun_runs. NRUN_ONLY=1: only these.
# Reveal ahead (TL_D3_R3_RVA=1, node/state_disk3_r3.tl d3s_rva_*): see
# rva_runs. RVA_ONLY=1: only these.
# DESTROYS_ONLY="2 4": only the nonce runs with destroys of the
# precompile, for those seeds (see destroy_runs).
# PART=a, b or c: only that third of the rest (no section above; the wrap
# script runs in c); the three and every section above run what one run
# without them does.
# Usage: bash tests/node/state_disk3/run.sh [seeds (default 4)] [steps (default 400)]
set -euo pipefail
cd "$(dirname "$0")/../../.."
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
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
pwsel_runs() {
  local S=src-tl CODEC
  # shellcheck disable=SC1091
  . "$S/node/sources.sh" > /dev/null
  CODEC="$S/rlp.tl $S/lib/mem.tl $S/lib/layout.tl $S/node/rlp.tl $S/node/codec.tl $S/node/tempo.tl $S/node/sig.tl"
  # shellcheck disable=SC2086
  tests/store/tlc build0 $S/rt.tl $S/sys.tl $S/node/hex.tl $CRYPTO $CODEC $S/node/mempool.tl $S/node/state_disk3_pwr.tl $S/drivers/node_d3q_rep.tl -o "$W/rep" > /dev/null
  local rr=0
  "$W/rep" > "$W/rep.out" 2>&1 || rr=$?
  if [ "$rr" = 0 ] && grep -q '^d3q replica rounds=80 ok=80 bad=0 ' "$W/rep.out"; then ok "pwsel: the worker's pool the validator's: $(tail -n 1 "$W/rep.out")"
  else bad "pwsel: exit $rr: $(tail -n 3 "$W/rep.out" | tr '\n' ' ')"; fi
  rr=0
  "$W/rep" can > "$W/repc.out" 2>&1 || rr=$?
  if [ "$rr" = 0 ] && grep -q ' caught=1 ' "$W/repc.out"; then ok "pwsel canary (a hash in the diff changed): caught"
  else bad "pwsel canary: exit $rr: $(tail -n 1 "$W/repc.out")"; fi
}
if [ -n "${PWSEL_ONLY:-}" ]; then
  pwsel_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi

nice sh tests/node/state_disk/build.sh full "$W/sf" > /dev/null
nice sh tests/node/state_disk/build.sh disk3 "$W/s3" > /dev/null
V2=1 nice sh scripts/harness/build-datadir.sh "$W/dt2" > /dev/null
sh src-tl/node/genesis.sh tests/store/vectors/tempo_dev.json - > "$W/g.lines"
P0=0x20c0000000000000000000000000000000000000
P1=0x20c0000000000000000000000000000000000001
FE=0xfeec000000000000000000000000000000000000
python3 -I tests/store/temposb_gen.py "$W/d1.bin" "$P0,$P1,$FE" 1500 --blocks-per-addr 2 --seed 7 --zero-every 7 --dup-every 11
TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$W/dt2" import "$W/a.v2" "$W/d1.bin" < "$W/g.lines" > "$W/imp2.out"
TL_V2_BUCKET=16 "$W/dt2" import "$W/n.v2" "$W/d1.bin" < "$W/g.lines" > /dev/null
ROOT2=$(sed -n 's/.* root=0x\([0-9a-f]*\).*/\1/p' "$W/imp2.out" | head -1)
# full mode loads the dump itself (prestate_bloat_file): its start root
# is the v2 import's
ROOT=$(sed -n 's/^G //p' <("$W/sf" 1 1 0 16 "$W/d1.bin" 1 < "$W/g.lines"))
[ -n "$ROOT" ] && [ "$ROOT" = "$ROOT2" ] && ok "full mode from the dump and the v2 import: the same root" || bad "roots: full mode $ROOT v2 import $ROOT2"

cmp_runs() { # tag full.out disk.out
  if [ "$(grep -c '^[RC] ' "$2")" -gt 0 ] && diff <(grep '^[GERC] ' "$2") <(grep '^[GERC] ' "$3") > "$W/diff"; then
    ok "$1: $(grep -c '^R ' "$2") roots, $(grep -c '^C ' "$2") commits alike"
  else
    bad "$1: full and disk3 differ: $(head -3 "$W/diff" | tr '\n' ' ')"
  fi
}
# the pipelined phase (W3): see the header. The driver's arguments 9
# (pipe 1) and 11 (stray roots every 3rd pipeline block)
r3s() { grep '^r3 ' "$1" | tail -1 | tr ' ' '\n' | sed -n "s/^$2=//p"; }
stx() { grep '^stx ' "$1" | tail -1 | tr ' ' '\n' | sed -n "s/^$2=//p"; }
# the driver's "K <n>" line (the r3 report may come between K and n)
kfin() { awk '/^K / { if ($2 ~ /^[0-9]+$/) { print $2; exit } kp = 1; next } kp == 1 && /^[0-9]+$/ { print $1; exit }' "$1"; }
PA="1 0 0 1 0 3"
pipe_runs() {
  for s in $(seq 1 "$SEEDS"); do
    # shellcheck disable=SC2086
    "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" $PA < "$W/g.lines" > "$W/pf.out" || bad "pipe seed $s: full run exit $?"
    for R in 0 1 4; do
      cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
      rp=0
      # shellcheck disable=SC2086
      TL_PIPE=1 TL_D3_R3=1 TL_D3_R3_W=$R "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" $PA < "$W/g.lines" > "$W/pd.out" 2>&1 || rp=$?
      t="pipe R=$R seed $s"
      if [ "$rp" = 0 ]; then cmp_runs "$t" "$W/pf.out" "$W/pd.out"; else bad "$t: exit $rp: $(grep -m1 'state_disk3' "$W/pd.out")"; fi
      # P deferred refused attached kept settled dropped waited
      read -r _ pdef _ patt pkept pset _ _ <<< "$(grep '^P ' "$W/pd.out" | head -1)"
      k=$(kfin "$W/pd.out")
      if [ -n "${pdef:-}" ] && [ "$pdef" -ge 25 ] && [ "$patt" -ge 20 ] && [ "$pkept" -ge 20 ] && [ "$pset" -ge 1 ] && [ -n "$k" ] && [ "$k" -ge 30 ]; then
        ok "$t: $pdef deferred, $patt attached, $pkept kept at the attach, $pset settled early, $k of 48 finalized from kept layers"
      else bad "$t: counters $(grep '^P ' "$W/pd.out") K $k"; fi
    done
  done
  "$W/sf" "$STEPS" 2 0 16 "$W/d1.bin" $PA < "$W/g.lines" > "$W/pf.out" || :
  for e in "TL_D3_R3_W=2 TL_D3_R3_EPOCH=1" "TL_D3_R3_W=1 TL_D3_MERGE_K=1 TL_V2_RECHECK=1" "TL_D3_R3_W=2 TL_V3_RT_MIB=1" "TL_D3_R3=0"; do
    cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
    rp=0
    # shellcheck disable=SC2086
    env TL_PIPE=1 TL_D3_R3=1 $e "$W/s3" "$STEPS" 2 0 16 "$W/p.v2" $PA < "$W/g.lines" > "$W/pd.out" 2>&1 || rp=$?
    read -r _ pdef _ _ _ _ _ _ <<< "$(grep '^P ' "$W/pd.out" | head -1)"
    if [ "$rp" != 0 ]; then bad "pipe $e: exit $rp: $(grep -m1 'state_disk3' "$W/pd.out")"
    elif [ "$e" = TL_D3_R3=0 ] && [ "${pdef:-x}" != 0 ]; then bad "pipe $e: $pdef deferred (v2's roots defer nothing)"
    elif [ "$e" != TL_D3_R3=0 ] && [ "${pdef:-0}" -lt 25 ]; then bad "pipe $e: only ${pdef:-0} deferred"
    else cmp_runs "pipe $e (${pdef:-0} deferred, $(r3s "$W/pd.out" restarts || :) restarts, $(grep -c '^state_disk3: evicted ' "$W/pd.out" || :) evictions)" "$W/pf.out" "$W/pd.out"; fi
  done
  # canaries: 1 the keep at an attach stages the slot with the open block
  # over it shown (the open block's values of keys both wrote kept as the
  # slot's: a merge's root check, exit 116, or the reopen's replay of the
  # WAL with v2's roots, exit 94, fails; the next block's commit heals the
  # state, so only those see it), 2 the 5th root taken off by a bit; each
  # caught in some of seeds 1-3
  for c in 1 2; do
    caught=0
    for s in 1 2 3; do
      # shellcheck disable=SC2086
      "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" $PA < "$W/g.lines" > "$W/pf.out" || :
      cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
      rp=0; ro=0
      # shellcheck disable=SC2086
      TL_PIPE=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3P_CANARY=$c "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" $PA < "$W/g.lines" > "$W/pd.out" 2>&1 || rp=$?
      "$W/s3" "$STEPS" 99 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/po.out" 2>&1 || ro=$?
      if [ "$rp/$ro" != 0/0 ] || ! diff <(grep '^[GERC] ' "$W/pf.out") <(grep '^[GERC] ' "$W/pd.out") > /dev/null; then caught=$((caught + 1)); fi
    done
    [ "$caught" -ge 1 ] && ok "pipe canary $c caught in $caught of 3 seeds" || bad "pipe canary $c not caught"
  done
  for ms in 200 600; do
    cp --sparse=always "$W/a.v2" "$W/pk.v2"; rm -f "$W/pk.v2.wal"
    # shellcheck disable=SC2086
    TL_PIPE=1 TL_D3_R3=1 TL_D3_R3_W=2 "$W/s3" "$STEPS" 3 0 16 "$W/pk.v2" $PA < "$W/g.lines" > /dev/null 2>&1 & kp=$!
    sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
    # shellcheck disable=SC2086
    "$W/sf" "$STEPS" 3 0 16 "$W/d1.bin" $PA < "$W/g.lines" > "$W/pf.out" || :
    rk=0
    # shellcheck disable=SC2086
    TL_PIPE=1 TL_D3_R3=1 TL_D3_R3_W=2 "$W/s3" "$STEPS" 99 0 16 "$W/pk.v2" $PA < "$W/g.lines" > "$W/pk.out" 2>&1 || rk=$?
    g=$(sed -n 's/^G //p' "$W/pk.out")
    if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$ROOT" ] || grep -q "^C [0-9]* $g\$" "$W/pf.out" || grep -q "^R [Zzyw] [0-9]* $g " "$W/pf.out"; }; then
      ok "pipe: killed at $ms ms, reopened at a commit and passes pipelined"
    else bad "pipe: killed at $ms ms, reopen exit $rk root $g: $(head -c 200 "$W/pk.out" | tr '\n' ' ')"; fi
  done
}
# the forked build child (node/state_disk3_kid.tl, driven by
# src-tl/tests/d3c_front.tl): with TL_D3C_T=1, half the random phase's
# blocks opened on a sealed block 1-3 pending slots above the head are
# executed by a child forked on the position, as a forked reader with the
# path's writes preloaded as its overlay's base (the stager's ring entries
# for the kept slots at its bottom, an export for the rest), and the
# validator loads the child's write set (ovl_load) and roots and seals it
# as its own: every G, E, R and C line alike with full mode, with v2's
# roots, r3 inline, the stager at 1 worker and at 2 with a 1 MiB budget,
# some blocks loaded, ring entries handed with the stager, and no child
# exit but 0, 81 (the ring moved) or 82 (a has_storage it cannot answer),
# so no child reached the table's writes (92) or r3's stream (100). With
# TL_D3C_T=2, watchers: a child reads every key the workload can touch at
# P in rounds while the validator goes on (its path's commits, evictions,
# drops; a commit off its path kills it first), each read equal to the
# validator's at P before the fork: some ok, none bad. Canaries: no base
# (TL_D3C_CAN=1) differs, and its watchers read bad; the base's wipes
# dropped (2) differs in some seed; the ring moved under the copy (3) makes
# every child with ring entries stop (81) and the run stays alike; a child
# that writes the table (4) stops with 92 and one that reaches r3's stream
# (5) with 100. KID_ONLY=1: only these.
kidv() { grep "^$2 " "$1" | tail -1 | tr ' ' '\n' | sed -n "s/^$3=//p"; }
kid_one() { # tag full.out mode env...
  local tag=$1 t=$3; shift 3
  cp --sparse=always "$W/a.v2" "$W/k.v2"; rm -f "$W/k.v2.wal"
  local rk=0
  env TL_D3C_T="$t" "$@" "$W/s3" "$STEPS" "$KS" 0 16 "$W/k.v2" 1 < "$W/g.lines" > "$W/kd.out" 2>&1 || rk=$?
  if [ "$rk" != 0 ]; then bad "$tag: exit $rk: $(grep -m1 'state_disk3\|v3_rt' "$W/kd.out")"; return 1; fi
  return 0
}
kid_runs() {
  for KS in $(seq 1 "$SEEDS"); do
    "$W/sf" "$STEPS" "$KS" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || bad "kid seed $KS: full run exit $?"
    for e in "TL_D3_R3=0" "TL_D3_R3=1 TL_D3_R3_W=0" "TL_D3_R3=1 TL_D3_R3_W=1 TL_D3_STX=1" "TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1 TL_D3X_RING=0 TL_D3X_PUNCH=1" "TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3R_LAG=1 TL_D3C_WEV=1"; do
      t="kid seed $KS $e"
      # shellcheck disable=SC2086
      if kid_one "$t" "$W/kf.out" 1 $e; then
        lo=$(kidv "$W/kd.out" kid loaded); ot=$(kidv "$W/kd.out" kid other); rg=$(kidv "$W/kd.out" kid ring)
        kp=$(kidv "$W/kd.out" kid kept)
        # a lagging child keeps the validator's view (node/state_disk2_rd.tl sd2r_keep)
        if [ "${lo:-0}" -ge 10 ] && [ "$ot" = 0 ] && { [ "${e#*STX}" = "$e" ] || [ "${rg:-0}" -ge 1 ]; } && { [ "${e#*LAG}" = "$e" ] || [ "${kp:-0}" -ge 10 ]; }; then
          cmp_runs "$t: $lo blocks built by children and loaded, $rg ring slots, ${kp:-0} kept the validator's view ($(kidv "$W/kd.out" kid unheld) moved on), $(kidv "$W/kd.out" kid hs) has_storage stops, $(kidv "$W/kd.out" kid folded_a)/$(kidv "$W/kd.out" kid folded_s) reads folded" "$W/kf.out" "$W/kd.out"
        else bad "$t: $(grep '^kid ' "$W/kd.out")"; fi
      fi
      t="kid watchers seed $KS $e"
      # shellcheck disable=SC2086
      if kid_one "$t" "$W/kf.out" 2 $e; then
        wo=$(kidv "$W/kd.out" watch ok); wb=$(kidv "$W/kd.out" watch bad); wt=$(kidv "$W/kd.out" watch other)
        kp=$(kidv "$W/kd.out" kid kept); uh=$(kidv "$W/kd.out" kid unheld)
        # lagging watchers keep the validator's view, and an eviction past it
        # after each fork (TL_D3C_WEV) moves some on
        if [ "${wo:-0}" -ge 1 ] && [ "$wb" = 0 ] && [ "$wt" = 0 ] && { [ "${e#*LAG}" = "$e" ] || { [ "${kp:-0}" -ge 1 ] && [ "${uh:-0}" -ge 1 ]; }; }; then
          cmp_runs "$t: $wo watched alike (${kp:-0} kept the validator's view, ${uh:-0} moved on) ($(kidv "$W/kd.out" watch path_commits) path commits under them), $(kidv "$W/kd.out" watch killed) killed by a commit off the path" "$W/kf.out" "$W/kd.out"
        else bad "$t: $(grep '^watch ' "$W/kd.out")"; fi
      fi
    done
  done
  # canaries over seeds 1-3
  local c1=0 c1w=0 c2=0 c6=0 c7=0 c8=0
  for KS in 1 2 3; do
    "$W/sf" "$STEPS" "$KS" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || :
    if kid_one "kid canary 1 seed $KS" "$W/kf.out" 1 TL_D3C_CAN=1; then
      diff <(grep '^[GERC] ' "$W/kf.out") <(grep '^[GERC] ' "$W/kd.out") > /dev/null || c1=$((c1 + 1))
    fi
    if kid_one "kid canary 1 watchers seed $KS" "$W/kf.out" 2 TL_D3C_CAN=1; then
      [ "$(kidv "$W/kd.out" watch bad)" -ge 1 ] && c1w=$((c1w + 1))
    fi
    if kid_one "kid canary 2 seed $KS" "$W/kf.out" 1 TL_D3C_CAN=2; then
      diff <(grep '^[GERC] ' "$W/kf.out") <(grep '^[GERC] ' "$W/kd.out") > /dev/null || c2=$((c2 + 1))
    fi
    # the fold (node/state_disk3_kid.tl d3c_fold) puts a wrong value: caught
    if kid_one "kid canary 6 seed $KS" "$W/kf.out" 1 TL_D3C_CAN=6 TL_V3_RT_MIB=1; then
      diff <(grep '^[GERC] ' "$W/kf.out") <(grep '^[GERC] ' "$W/kd.out") > /dev/null || c6=$((c6 + 1))
    fi
    # a watcher that kept the validator's view answers a miss from it past the
    # lag rule (node/state_disk3_rd.tl d3r_miss_ok) while the validator evicts
    # past that view (TL_D3C_WEV): read bad
    if kid_one "kid canary 8 watchers seed $KS" "$W/kf.out" 2 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3R_LAG=1 TL_D3C_WEV=1 TL_D3C_CAN=8; then
      [ "$(kidv "$W/kd.out" watch bad)" -ge 1 ] && c8=$((c8 + 1))
    fi
    # a child's write takes a slot handle that is stale or another key's
    # (node/state_disk3_rd.tl d3r_hrec): caught
    if kid_one "kid canary 7 seed $KS" "$W/kf.out" 1 TL_D3C_CAN=7; then
      diff <(grep '^[GERC] ' "$W/kf.out") <(grep '^[GERC] ' "$W/kd.out") > /dev/null || c7=$((c7 + 1))
    fi
  done
  [ "$c6" -ge 1 ] && ok "kid: a folded read off by a bit caught in $c6 of 3 seeds" || bad "kid: the fold canary not caught"
  [ "$c8" -ge 1 ] && ok "kid: a kept view answering past the lag rule read bad by watchers in $c8 of 3 seeds" || bad "kid: the kept-view canary not caught"
  [ "$c7" -ge 1 ] && ok "kid: a write taking a stale or another key's handle caught in $c7 of 3 seeds" || bad "kid: the handle canary not caught"
  [ "$c1" -ge 1 ] && ok "kid: no base preloaded caught in $c1 of 3 seeds" || bad "kid: the no-base canary not caught"
  [ "$c1w" -ge 1 ] && ok "kid: no base preloaded read bad by watchers in $c1w of 3 seeds" || bad "kid: the no-base canary not caught by watchers"
  [ "$c2" -ge 1 ] && ok "kid: the base's wipes dropped caught in $c2 of 3 seeds" || bad "kid: the dropped-wipe canary not caught"
  KS=1
  "$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || :
  if kid_one "kid canary 3" "$W/kf.out" 1 TL_D3_R3=1 TL_D3_R3_W=1 TL_D3_STX=1 TL_D3C_CAN=3; then
    mv=$(kidv "$W/kd.out" kid moved); ot=$(kidv "$W/kd.out" kid other); lo=$(kidv "$W/kd.out" kid loaded); rg=$(kidv "$W/kd.out" kid ring)
    if [ "${mv:-0}" -ge 1 ] && [ "$ot" = 0 ] && [ "$rg" = 0 ] && [ "${lo:-0}" -ge 1 ]; then
      cmp_runs "kid: the ring moved under the copy: $mv children stopped (81), $lo without ring entries loaded" "$W/kf.out" "$W/kd.out"
    else bad "kid canary 3: $(grep '^kid ' "$W/kd.out")"; fi
  fi
  for cs in "4 92 TL_D3_R3=0" "5 100 TL_D3_R3=1 TL_D3_R3_W=1"; do
    read -r c code e <<< "$cs"
    # shellcheck disable=SC2086
    if kid_one "kid canary $c" "$W/kf.out" 1 TL_D3C_CAN=$c $e; then
      lo=$(kidv "$W/kd.out" kid loaded); la=$(kidv "$W/kd.out" kid last); ot=$(kidv "$W/kd.out" kid other)
      if [ "$lo" = 0 ] && [ "${ot:-0}" -ge 1 ] && [ "$la" = "$code" ]; then
        cmp_runs "kid: a child stopped by canary $c exits $code ($ot of them)" "$W/kf.out" "$W/kd.out"
      else bad "kid canary $c: $(grep '^kid ' "$W/kd.out")"; fi
    fi
  done
}
# The build worker's feed (W2, node/state_disk3_r3.tl D3sFeed, TL_D3SF=1),
# driven by src-tl/tests/d3c_front.tl's TL_D3SF_T over the build child:
# each child's write set is fed into r3 at the position the child built on,
# before its block opens, in three slices cut at record boundaries (as the
# build worker's chunks), and the load adopts it (1: the table's writes
# stream nothing, the tail is fed at the take); or it is fed and given up,
# by a void (2) or by a close at the base (3), which ends it first, with
# r3's root at the base taken before the feed and after it equal (every
# key sent again; else exit 79). Every G, E, R and C line alike with full
# mode, at r3 inline, 2 workers and 2 with the stager, with the adopts (1)
# or ends (2, 3) counted and no mismatch; and as 1 with the write set in
# the kinds that carry their hashed keys (4: the build worker's 5, 6, 7).
# And fed at the base (whether or not it was rooted before its seal), then rooted there twice:
# the first close ends the feed before r3_close, so both roots are equal
# (5); its canary, the undo after r3_close (TL_D3SF_CAN=4), is caught.
# Canaries: a fed value off by a bit (TL_D3SF_CAN=1) is found by the load's
# hash and every key sent again: alike; the same with the check skipped (2)
# is caught; an undo that sends nothing again (3) is caught. FEED_ONLY=1:
# only these.
feedv() { grep '^feed ' "$1" | tail -1 | tr ' ' '\n' | sed -n "s/^$2=//p"; }
feed_can() { # env...: 0 when the run differs from full mode or fails
  cp --sparse=always "$W/a.v2" "$W/k.v2"; rm -f "$W/k.v2.wal"
  local rk=0
  env TL_D3C_T=1 "$@" "$W/s3" "$STEPS" "$KS" 0 16 "$W/k.v2" 1 < "$W/g.lines" > "$W/kd.out" 2>&1 || rk=$?
  [ "$rk" != 0 ] && return 0
  diff <(grep '^[GERC] ' "$W/kf.out") <(grep '^[GERC] ' "$W/kd.out") > /dev/null && return 1
  return 0
}
feed_runs() {
  for KS in $(seq 1 "$SEEDS"); do
    "$W/sf" "$STEPS" "$KS" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || bad "feed seed $KS: full run exit $?"
    for e in "TL_D3_R3_W=0" "TL_D3_R3_W=2" "TL_D3_R3_W=2 TL_D3_STX=1"; do
      for t in 1 2 3 4 5; do
        tag="feed $t seed $KS $e"
        # shellcheck disable=SC2086
        if kid_one "$tag" "$W/kf.out" 1 TL_D3_R3=1 TL_D3SF=1 TL_D3SF_T=$t $e; then
          ad=$(feedv "$W/kd.out" adopted); vo=$(feedv "$W/kd.out" void)
          mi=$(feedv "$W/kd.out" mism); lo=$(kidv "$W/kd.out" kid loaded)
          if { [ "$t" = 1 ] || [ "$t" = 4 ]; } && [ "${ad:-0}" -ge 10 ] && [ "${mi:-1}" = 0 ] && [ "$ad" -ge $((${lo:-0} - 2)) ]; then
            cmp_runs "$tag: $ad of $lo loaded write sets adopted ($(feedv "$W/kd.out" recs) records fed, $(feedv "$W/kd.out" take) refused at the take, $(feedv "$W/kd.out" moved) ended by a move)" "$W/kf.out" "$W/kd.out"
          elif [ "$t" = 5 ] && [ "$(feedv "$W/kd.out" close)" -ge 10 ] && [ "${ad:-1}" = 0 ]; then
            cmp_runs "$tag: $(feedv "$W/kd.out" close) fed at the base and ended by a close there: the two roots equal" "$W/kf.out" "$W/kd.out"
          elif [ "$t" != 1 ] && [ "$t" != 4 ] && [ "$(feedv "$W/kd.out" void)$(feedv "$W/kd.out" close)" != 00 ] && [ "${ad:-1}" = 0 ] && [ "$(feedv "$W/kd.out" resent)" -ge 10 ]; then
            cmp_runs "$tag: $(feedv "$W/kd.out" void) voided, $(feedv "$W/kd.out" close) ended by a close, $(feedv "$W/kd.out" resent) keys sent again, the base's root unmoved" "$W/kf.out" "$W/kd.out"
          else bad "$tag: $(grep '^feed ' "$W/kd.out") $(grep '^kid ' "$W/kd.out" | cut -c1-80)"; fi
        fi
      done
    done
  done
  local c2=0 c3=0 c4=0
  for KS in 1 2 3; do
    "$W/sf" "$STEPS" "$KS" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || :
    if kid_one "feed canary 1 seed $KS" "$W/kf.out" 1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3SF=1 TL_D3SF_T=1 TL_D3SF_CAN=1; then
      mi=$(feedv "$W/kd.out" mism)
      if [ "${mi:-0}" -ge 1 ]; then
        cmp_runs "feed: a fed value off by a bit found by the load's hash in $mi blocks, sent again (seed $KS)" "$W/kf.out" "$W/kd.out"
      else bad "feed canary 1 seed $KS: $(grep '^feed ' "$W/kd.out")"; fi
    fi
    feed_can TL_D3_R3=1 TL_D3_R3_W=2 TL_D3SF=1 TL_D3SF_T=1 TL_D3SF_CAN=2 && c2=$((c2 + 1))
    feed_can TL_D3_R3=1 TL_D3_R3_W=2 TL_D3SF=1 TL_D3SF_T=2 TL_D3SF_CAN=3 && c3=$((c3 + 1))
    feed_can TL_D3_R3=1 TL_D3_R3_W=2 TL_D3SF=1 TL_D3SF_T=5 TL_D3SF_CAN=4 && c4=$((c4 + 1))
  done
  [ "$c2" -ge 1 ] && ok "feed: a fed value off by a bit with the load's check skipped caught in $c2 of 3 seeds" || bad "feed: the unchecked-adopt canary not caught"
  [ "$c3" -ge 1 ] && ok "feed: an undo that sends nothing again caught in $c3 of 3 seeds" || bad "feed: the no-resend canary not caught"
  [ "$c4" -ge 1 ] && ok "feed: a close that ends the feed after r3_close caught in $c4 of 3 seeds" || bad "feed: the late-undo canary not caught"
}
# chunked write sets (W3, TL_D3_PWCH: node/state_disk3_fx.tl's build
# worker streams its write set in chunks; node/state_disk3_rd.tl
# d3r_cx_dump), driven by the build child (src-tl/tests/d3c_front.tl):
# with TL_D3_PWCH=1 and small chunks (TL_D3_PWCH_N=4 and 1 records: a
# block here writes at most 24 times) the child appends a chunk at each
# step of its block with no checkpoint open once that many records were
# written since the last one, and at its end,
# and this process checks the chunks' running hash and loads them in order:
# every G, E, R and C line alike with full mode and with the same seed's
# child run without chunks (one write set), in v2 and r3 (inline and the
# stager), chunks counted and none refused; with the hashed keys appended
# (TL_D3_PWCH_HK=1: kinds 7, 5 and 6, each key's keccak checked before
# the load) alike and none bad, and those fed into r3 by W2's feed
# (TL_D3SF=1 TL_D3SF_T=1) and adopted at the load. Canary: a byte of the
# first chunk flipped after its hash (TL_D3_PWCH_CAN=1) is refused (those
# blocks executed here) and the run stays alike. PWCH_ONLY=1: only these.
chunk_runs() {
  local cb=0
  for KS in $(seq 1 "$SEEDS"); do
    "$W/sf" "$STEPS" "$KS" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || bad "chunk seed $KS: full run exit $?"
    for e in "TL_D3_R3=0" "TL_D3_R3=1 TL_D3_R3_W=0" "TL_D3_R3=1 TL_D3_R3_W=1 TL_D3_STX=1"; do
      # shellcheck disable=SC2086
      kid_one "chunk seed $KS $e: one write set" "$W/kf.out" 1 $e || continue
      cp "$W/kd.out" "$W/k1.out"
      for n in 4 1; do
        t="chunk seed $KS $e N=$n"
        # shellcheck disable=SC2086
        if kid_one "$t" "$W/kf.out" 1 $e TL_D3_PWCH=1 TL_D3_PWCH_N=$n; then
          lo=$(kidv "$W/kd.out" kid loaded); ot=$(kidv "$W/kd.out" kid other)
          ch=$(kidv "$W/kd.out" kidcx chunks); cbad=$(kidv "$W/kd.out" kidcx bad)
          if [ "${lo:-0}" -ge 10 ] && [ "$ot" = 0 ] && [ "${ch:-0}" -gt "$lo" ] && [ "$cbad" = 0 ] && diff <(grep '^[GERC] ' "$W/k1.out") <(grep '^[GERC] ' "$W/kd.out") > /dev/null; then
            cmp_runs "$t: $lo write sets loaded from $ch chunks, alike with one write set" "$W/kf.out" "$W/kd.out"
          else bad "$t: $(grep '^kid' "$W/kd.out" | tr '\n' ' ')"; fi
        fi
      done
    done
    t="chunk seed $KS hk"
    if kid_one "$t" "$W/kf.out" 1 TL_D3_R3=1 TL_D3_R3_W=1 TL_D3_PWCH=1 TL_D3_PWCH_N=4 TL_D3_PWCH_HK=1; then
      lo=$(kidv "$W/kd.out" kid loaded); ch=$(kidv "$W/kd.out" kidcx chunks); hb=$(kidv "$W/kd.out" kidcx hk_bad); cbad=$(kidv "$W/kd.out" kidcx bad)
      if [ "${lo:-0}" -ge 10 ] && [ "${ch:-0}" -gt "$lo" ] && [ "$hb" = 0 ] && [ "$cbad" = 0 ]; then
        cmp_runs "$t: $lo write sets of kinds 7, 5 and 6 from $ch chunks, every hashed key keccak's" "$W/kf.out" "$W/kd.out"
      else bad "$t: $(grep '^kid' "$W/kd.out" | tr '\n' ' ')"; fi
    fi
    # the chunks (kinds 7, 5 and 6) fed into r3 as W2's feed takes them
    # (TL_D3SF_T=1: in three slices before the block opens, the rest at the
    # load), and adopted
    t="chunk seed $KS fed"
    if kid_one "$t" "$W/kf.out" 1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_PWCH=1 TL_D3_PWCH_N=4 TL_D3_PWCH_HK=1 TL_D3SF=1 TL_D3SF_T=1; then
      lo=$(kidv "$W/kd.out" kid loaded); ch=$(kidv "$W/kd.out" kidcx chunks); ad=$(feedv "$W/kd.out" adopted); mi=$(feedv "$W/kd.out" mism)
      if [ "${lo:-0}" -ge 10 ] && [ "${ch:-0}" -gt "$lo" ] && [ "${ad:-0}" -ge $((${lo:-0} - 2)) ] && [ "${mi:-1}" = 0 ]; then
        cmp_runs "$t: $ad of $lo chunked write sets ($ch chunks) fed and adopted" "$W/kf.out" "$W/kd.out"
      else bad "$t: $(grep '^feed ' "$W/kd.out") $(grep '^kid' "$W/kd.out" | tr '
' ' ' | cut -c1-200)"; fi
    fi
    if kid_one "chunk canary seed $KS" "$W/kf.out" 1 TL_D3_PWCH=1 TL_D3_PWCH_N=4 TL_D3_PWCH_CAN=1; then
      cbad=$(kidv "$W/kd.out" kidcx bad)
      if [ "${cbad:-0}" -ge 1 ] && diff <(grep '^[GERC] ' "$W/kf.out") <(grep '^[GERC] ' "$W/kd.out") > /dev/null; then
        cb=$((cb + cbad))
      else bad "chunk canary seed $KS: $(grep '^kid' "$W/kd.out" | tr '\n' ' ')"; fi
    fi
  done
  [ "$cb" -ge 1 ] && ok "chunk: a byte flipped after its chunk's hash refused in $cb write sets (executed here, alike)" || bad "chunk: the flipped-byte canary not caught"
}
# verifier workers (W1, node/state_disk3_par.tl, driven by
# src-tl/tests/d3w_front.tl): N = 2..4 forked workers read every key the
# workload can touch through their base (the stager's ring entries of the
# kept slots at the path's bottom, the rest of the path and the open
# block's writes exported) on blocks 1-3 pending slots above the head,
# each read checked against the validator's value at that position:
# TL_D3W_T=1 the validator waits and loads worker 0's execution of the
# block (every G, E, R and C line alike with full mode); 2 watchers that
# read in rounds while the validator goes on (path commits, evictions,
# drops; a commit off the path kills them first); 3 persistent workers
# forked once, taking a hand per job (d3w_begin / d3w_end) while the
# validator goes on. With v2's roots, the stager at 1 worker and at 2 with
# a 1 MiB budget: some alike, none bad, no exit but 0, 78, 81, 82 or a
# kill by a commit off the path (so none reached the table's writes, 92,
# or r3's stream, 100), ring hands with the stager. Canaries: no base
# (TL_D3W_CAN=1) and the base's wipes dropped (2) read bad in some seed,
# the ring moved under the reads (3) stops workers with ring entries (81)
# or refuses their begin, a worker that writes the table (4) stops with 92
# and one that reaches r3's stream (5) with 100. A second claim of one
# token does not compile (bugrev/d3w_claim_twice). PAR_ONLY=1: only these.
parv() { grep "^par " "$1" | tail -1 | tr ' ' '\n' | sed -n "s/^$2=//p"; }
par_one() { # tag mode env...: the run into $W/pw.out, 0 when it exited 0
  local tag=$1 m=$2; shift 2
  cp --sparse=always "$W/a.v2" "$W/w.v2"; rm -f "$W/w.v2.wal"
  local rk=0
  env TL_D3W_T="$m" "$@" "$W/s3" "$STEPS" "$KS" 0 16 "$W/w.v2" 1 < "$W/g.lines" > "$W/pw.out" 2>&1 || rk=$?
  if [ "$rk" != 0 ]; then bad "$tag: exit $rk: $(grep -m1 'state_disk3\|v3_rt\|^par ' "$W/pw.out")"; return 1; fi
  return 0
}
par_runs() {
  for KS in $(seq 1 "$SEEDS"); do
    "$W/sf" "$STEPS" "$KS" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || bad "par seed $KS: full run exit $?"
    for e in "TL_D3_R3=0" "TL_D3_R3=1 TL_D3_R3_W=1 TL_D3_STX=1" "TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1"; do
      for m in 1 2 3; do
        t="par mode $m seed $KS $e"
        # shellcheck disable=SC2086
        if par_one "$t" "$m" $e; then
          o=$(parv "$W/pw.out" ok); b=$(parv "$W/pw.out" bad); x=$(parv "$W/pw.out" other); lo=$(parv "$W/pw.out" loaded); rh=$(parv "$W/pw.out" ring_hands)
          if [ "${o:-0}" -ge 1 ] && [ "$b" = 0 ] && [ "$x" = 0 ] && { [ "$m" != 1 ] || [ "${lo:-0}" -ge 1 ]; } && { [ "${e#*STX}" = "$e" ] || [ "${rh:-0}" -ge 1 ]; }; then
            cmp_runs "$t: $o read alike ($lo loaded, $(parv "$W/pw.out" hands) hands, $rh with ring entries, $(parv "$W/pw.out" path_commits) path commits under them, $(parv "$W/pw.out" killed) killed, $(parv "$W/pw.out" void) void, $(parv "$W/pw.out" moved) moved, $(parv "$W/pw.out" hs) has_storage stops)" "$W/kf.out" "$W/pw.out"
          else bad "$t: $(grep '^par ' "$W/pw.out")"; fi
        fi
      done
    done
  done
  # canaries: no base, the base's wipes dropped (bad in some seed of 1-3)
  local c
  for c in 1 2; do
    for m in 2 3; do
      local caught=0
      for KS in 1 2 3; do
        # shellcheck disable=SC2086
        par_one "par canary $c mode $m seed $KS" "$m" TL_D3W_CAN=$c TL_D3_R3=0 > /dev/null || :
        [ "$(parv "$W/pw.out" bad)" -ge 1 ] 2> /dev/null && caught=$((caught + 1))
      done
      [ "$caught" -ge 1 ] && ok "par: canary $c caught by mode $m in $caught of 3 seeds" || bad "par: canary $c not caught by mode $m"
    done
  done
  KS=1
  "$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/kf.out" || :
  for m in 1 3; do
    if par_one "par canary 3 mode $m" "$m" TL_D3_R3=1 TL_D3_R3_W=1 TL_D3_STX=1 TL_D3W_CAN=3; then
      mv=$(parv "$W/pw.out" moved); x=$(parv "$W/pw.out" other); b=$(parv "$W/pw.out" bad)
      if [ "${mv:-0}" -ge 1 ] && [ "$x" = 0 ] && [ "$b" = 0 ]; then
        cmp_runs "par: the ring moved under the reads: $mv workers stopped or refused (mode $m)" "$W/kf.out" "$W/pw.out"
      else bad "par canary 3 mode $m: $(grep '^par ' "$W/pw.out")"; fi
    fi
  done
  for cs in "4 92 TL_D3_R3=0" "5 100 TL_D3_R3=1 TL_D3_R3_W=1"; do
    read -r c code e <<< "$cs"
    # shellcheck disable=SC2086
    if par_one "par canary $c" 1 TL_D3W_CAN=$c $e; then
      o=$(parv "$W/pw.out" ok); la=$(parv "$W/pw.out" last); x=$(parv "$W/pw.out" other)
      if [ "$o" = 0 ] && [ "${x:-0}" -ge 1 ] && [ "$la" = "$code" ]; then
        cmp_runs "par: workers stopped by canary $c exit $code ($x of them)" "$W/kf.out" "$W/pw.out"
      else bad "par canary $c: $(grep '^par ' "$W/pw.out")"; fi
    fi
  done
}
if [ -n "${PAR_ONLY:-}" ]; then
  par_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
# r3 restarted under the stager past its memory budget (docs/engine/r3_bound.md;
# TL_D3_R3_XU: a budget of 64 live units, so restarts come every few blocks;
# TL_D3X_SLOW=2: the stager waits 2 ms before each entry, so entries wait in
# the ring at a restart): the validator stops the workers, the stager merges
# its layers and forks the new ones, the published entries from its point
# stream in. At 1 and 2 workers every G, E, R and C line alike, at least one
# restart and one record caught up; at 2 workers with a merge forked after
# every block too (TL_D3_MERGE_K=1), so a merge is in flight at most
# restarts (the stager adopts it before its own: bugrev/d3x_r3_merge_inflight).
# No old worker left unreaped at a fork (unreaped=0: a pid the stager forgets
# stays a zombie, and enough of them stop fork: bugrev/d3x_r3_zombie).
# Canaries: the catch-up streams nothing (TL_D3S_XCAN=1) or starts one entry
# late (TL_D3S_XCAN=2): caught. The same with TL_D3X_SETTLE=stream (the
# stager forks the workers over its pages as they are and the validator
# streams the finalized layers above them first), where a merge in flight
# goes on beside the restart, and its canary (TL_D3S_XCAN=4: the newest
# layer not streamed) caught too. One stream run with TL_D3X_LOG=1 prints
# the stager's X lines (an entry's, a merge's, a settle's), at least one
# for each merge and settle the last stx line counts (the run goes on
# after it). One run with TL_D3_R3_STATS=1 (an r3: line every root): every
# r3: line's changes counted from the restarted workers' zero, no number
# of 16 digits or more (a baseline kept from the old workers wraps). XREST_ONLY=1:
# only these.
xrest_one() { # tag env...
  local t=$1; shift
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  env TL_D3_R3=1 TL_D3_STX=1 TL_D3_R3_XU=64 TL_D3X_SLOW=2 "$@" "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  xr=$(stx "$W/x.out" xrest || :)
  xc=$(stx "$W/x.out" xcat || :)
  xu=$(stx "$W/x.out" unreaped || :)
  if [ "$rx" = 0 ] && [ "${xr:-0}" -ge 1 ] && [ "${xc:-0}" -ge 1 ] && [ "$xu" = 0 ]; then cmp_runs "$t seed $s ($xr restarts, $xc records caught up, $(stx "$W/x.out" taken) taken)" "$W/f.out" "$W/x.out"
  else bad "$t seed $s: exit $rx restarts ${xr:-none} caught up ${xc:-none} unreaped ${xu:-none} $(grep -m1 'state_disk3' "$W/x.out" || :)"; fi
}
# r3's eviction under the stager (store/r3.tl r3_evict, node/state_disk3_r3.tl
# d3s_evict; docs/engine/r3_bound.md "Eviction"): TL_D3_R3_EVICT=1 with
# TL_D3_R3_EVALL=1 (at every generation the stager publishes) and merges
# after every block (TL_D3_MERGE_K=1), so each worker moves its view to the
# newest generation and frees the storage tries untouched since the close of
# the block its pages hold, and (TL_D3_R3_EVD=2) makes stubs of cold clean
# subtrees at nibble depth 2 or more inside the tries it keeps, many times
# a run: at 1, 2 and 4 workers every
# G, E, R and C line alike, evictions asked, tries freed and none refused.
# Canary TL_D3_R3_EVCAN=1 (the newest close named instead of the
# generation's) must be caught. EVICT_ONLY=1: only these.
evict_one() { # tag env...
  local t=$1; shift
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  env TL_D3_R3=1 TL_D3_STX=1 TL_D3_R3_EVICT=1 TL_D3_R3_EVALL=1 TL_D3_MERGE_K=1 "$@" "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  el=$(grep '^state_disk3: r3 evictions ' "$W/x.out" | tail -1 || :)
  en=$(echo "$el" | awk '{print $4}'); et=$(echo "$el" | awk '{print $6}'); ef=$(echo "$el" | awk '{print $8}'); es=$(echo "$el" | awk '{print $10}')
}
evict_runs() {
  for R in 1 2 4; do
    for s in 1 2; do
      evict_one "stager eviction R=$R" TL_D3_R3_W=$R TL_D3_R3_EVD=2
      if [ "$rx" = 0 ] && [ "${en:-0}" -ge 1 ] && [ "${et:-0}" -ge 1 ] && [ "${es:-0}" -ge 1 ] && [ "${ef:-1}" = 0 ]; then cmp_runs "stager eviction R=$R seed $s ($en evictions, $et tries and $es subtrees freed)" "$W/f.out" "$W/x.out"
      else bad "stager eviction R=$R seed $s: exit $rx evictions ${en:-none} tries ${et:-none} refused ${ef:-none} $(grep -m1 'state_disk3: r3 failed' "$W/x.out" || :)"; fi
      # with a target (TL_D3_R3_EVTU live units): the oldest cold subtrees
      # first, stopping part way
      evict_one "stager eviction target R=$R" TL_D3_R3_W=$R TL_D3_R3_EVD=2 TL_D3_R3_EVTU=${EVTU:-2048}
      if [ "$rx" = 0 ] && [ "${en:-0}" -ge 1 ] && [ "${ef:-1}" = 0 ]; then cmp_runs "stager eviction target R=$R seed $s ($en evictions, $et tries and ${es:-0} subtrees freed)" "$W/f.out" "$W/x.out"
      else bad "stager eviction target R=$R seed $s: exit $rx evictions ${en:-none} refused ${ef:-none} $(grep -m1 'state_disk3: r3 failed' "$W/x.out" || :)"; fi
      # the start past TL_D3_R3_EVNEAR=1 percent of the budget instead of
      # EVALL's every generation: evictions asked, every line alike. The
      # budget is fixed (1,536 MiB, the default without a cgroup): the
      # default scales with the cgroup's limit over the workers, and a
      # footprint's first step (64 MiB) is past 1% of it
      evict_one "stager eviction near R=$R" TL_D3_R3_W=$R TL_D3_R3_EVD=2 TL_D3_R3_EVALL=0 TL_D3_R3_MIB=1536 TL_D3_R3_EVNEAR=1
      if [ "$rx" = 0 ] && [ "${en:-0}" -ge 1 ] && [ "${ef:-1}" = 0 ]; then cmp_runs "stager eviction near R=$R seed $s ($en evictions, $et tries and ${es:-0} subtrees freed)" "$W/f.out" "$W/x.out"
      else bad "stager eviction near R=$R seed $s: exit $rx evictions ${en:-none} refused ${ef:-none} $(grep -m1 'state_disk3: r3 failed' "$W/x.out" || :)"; fi
      # and without it, the same budget's three quarters is never reached
      # here: none asked, so the knob is what started them
      evict_one "stager eviction near off R=$R" TL_D3_R3_W=$R TL_D3_R3_EVD=2 TL_D3_R3_EVALL=0 TL_D3_R3_MIB=1536
      if [ "$rx" = 0 ] && [ "${en:-0}" = 0 ]; then cmp_runs "stager eviction near off R=$R seed $s (none asked)" "$W/f.out" "$W/x.out"
      else bad "stager eviction near off R=$R seed $s: exit $rx evictions ${en:-none}"; fi
    done
  done
  caught=0
  for s in 1 2 3; do
    evict_one "stager eviction canary" TL_D3_R3_W=2 TL_D3_R3_EVCAN=1
    if [ "$rx" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then caught=$((caught + 1)); fi
  done
  if [ "$caught" -ge 1 ]; then ok "stager eviction canary (the newest close named) caught in $caught of 3 seeds"; else bad "stager eviction canary not caught"; fi
  # the provider's kept bucket after an eviction (store/v3_r3p.tl
  # r3p_advance): R=4 seed 2 with kept buckets (TL_D3_R3_PROV=0), EVREP runs (default
  # 50) all alike with full mode; canary 7 (the kept bucket outlives the
  # view advance, so an evicted trie reloads from the old view's leaves;
  # 12 of 30 runs failed before the fix, about 1 in 10 with this canary)
  # must be caught within 40 runs
  s=2; nf=0; n=${EVREP:-50}; i=0
  while [ $i -lt $n ]; do
    evict_one "stager eviction kept bucket" TL_D3_R3_W=4 TL_D3_R3_PROV=0
    if [ "$rx" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then nf=$((nf + 1)); fi
    i=$((i + 1))
  done
  if [ $nf -eq 0 ]; then ok "stager eviction R=4 seed 2 over the kept buckets: $n of $n alike"; else bad "stager eviction R=4 seed 2 over the kept buckets: $nf of $n failed"; fi
  caught=0; i=0
  while [ $i -lt 40 ] && [ $caught -eq 0 ]; do
    evict_one "stager eviction kept-bucket canary" TL_D3_R3_W=4 TL_D3_R3_PROV=0 TL_D3_R3_PCAN=7
    i=$((i + 1))
    if [ "$rx" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then caught=$i; fi
  done
  if [ $caught -ge 1 ]; then ok "stager eviction canary 7 (a kept bucket past the view advance) caught at run $caught"; else bad "stager eviction canary 7 not caught in 40 runs"; fi
}
# TL_D3_R3_PROV=4 and 5 (node/state_disk3_r3.tl d3s_pv_move): the provider
# starts at 3 and moves to 0 once: at the first restart past the budget
# (5: the stager forks the new workers at 0), or in place at a close, every
# worker told by a record (4: a worker's footprint at 1% of a budget of
# 1,500 live units, TL_D3_R3_PVFP=1, so the move comes before the first
# restart and the restarts after it fork at 0; or, with the footprint off
# and a budget of 20,000, the reveals' window at TL_D3_R3_PVRV=1 a close
# over TL_D3_R3_PVN=2 closes). At 1 and 2
# workers, merge and stream, every G, E, R and C line alike with
# TL_D3H_CHECK=1, the move's line printed once with its trigger. Without the
# stager (no budget restart) the reveals' move in place, inline and at 4
# workers, alike too. PROV_ONLY=1: only these.
pv_line() { # out trigger: 0 when the move's line is there once, with its trigger
  [ "$(grep -c '^state_disk3: r3 provider auto -> 0 at block ' "$1")" = 1 ] && grep -q "^state_disk3: r3 provider auto -> 0 at block [0-9][0-9]* ($2)$" "$1"
}
PVRATE="TL_D3_R3_PROV=4 TL_D3_R3_PVFP=0 TL_D3_R3_PVRV=1 TL_D3_R3_PVN=2 TL_D3_R3_PVSK=0"
prov_runs() {
  for mode in merge stream; do
    for R in 1 2; do
      for s in 1 2; do
        # at the first restart (64 units: one every few closes)
        xrest_one "stager PROV auto (restart, $mode) R=$R" TL_D3_R3_W=$R TL_D3X_SETTLE=$mode TL_D3H_CHECK=1 TL_D3_R3_PROV=5
        if pv_line "$W/x.out" restart; then ok "stager PROV auto (restart, $mode) R=$R seed $s: $(grep -m1 '^state_disk3: r3 provider auto' "$W/x.out")"
        else bad "stager PROV auto (restart, $mode) R=$R seed $s: $(grep -c '^state_disk3: r3 provider auto' "$W/x.out" || :) move lines $(grep -m1 '^state_disk3: r3 provider auto' "$W/x.out" || :)"; fi
        # in place: the footprint's at a budget of 1,500 units, so the move
        # comes first and the restarts after it fork the workers at 0; the
        # reveals' at 20,000 (it waits for the warm-up, which a restart
        # every few closes can outrun), no restart needed
        for v in footprint reveals; do
          e="TL_D3_R3_PROV=4 TL_D3_R3_PVFP=1 TL_D3_R3_XU=1500"
          xmin=1
          [ "$v" = reveals ] && e="$PVRATE TL_D3_R3_XU=20000" && xmin=0
          "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
          cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
          rx=0
          # shellcheck disable=SC2086
          env TL_D3_R3=1 TL_D3_STX=1 TL_D3X_SLOW=2 TL_D3_R3_W=$R TL_D3X_SETTLE=$mode TL_D3H_CHECK=1 $e "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
          xr=$(stx "$W/x.out" xrest || :)
          if [ "$rx" = 0 ] && pv_line "$W/x.out" "$v" && [ "${xr:-0}" -ge "$xmin" ]; then cmp_runs "stager PROV auto ($v, $mode) R=$R seed $s ($xr restarts): $(grep -m1 '^state_disk3: r3 provider auto' "$W/x.out")" "$W/f.out" "$W/x.out"
          else bad "stager PROV auto ($v, $mode) R=$R seed $s: exit $rx, restarts ${xr:-none}, $(grep -c '^state_disk3: r3 provider auto' "$W/x.out" || :) move lines $(grep -m1 'state_disk3: r3 provider auto\|r3 failed' "$W/x.out" || :)"; fi
        done
      done
    done
  done
  for R in 0 4; do
    for s in 1 2; do
      "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
      cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
      rx=0
      # shellcheck disable=SC2086
      env TL_D3_R3=1 TL_D3_R3_W=$R TL_D3H_CHECK=1 $PVRATE "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
      if [ "$rx" = 0 ] && pv_line "$W/x.out" reveals; then cmp_runs "PROV auto (reveals, no stager) R=$R seed $s: $(grep -m1 '^state_disk3: r3 provider auto' "$W/x.out")" "$W/f.out" "$W/x.out"
      else bad "PROV auto (reveals, no stager) R=$R seed $s: exit $rx $(grep -m1 'state_disk3: r3 provider auto\|r3 failed' "$W/x.out" || :)"; fi
    done
  done
}
# TL_D3_R3_SHARE=P (node/state_disk3_r3.tl d3s_mib_def): the default
# per-worker budget is P percent of the process's memory over the workers
# (25 when unset, 0 or past 100), so 50 doubles it (within a MiB), and an
# explicit TL_D3_R3_MIB wins.
share_runs() {
  local m
  m=""
  for e in "" TL_D3_R3_SHARE=25 TL_D3_R3_SHARE=50 TL_D3_R3_SHARE=0 "TL_D3_R3_SHARE=50 TL_D3_R3_MIB=777"; do
    cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
    # shellcheck disable=SC2086
    env TL_D3_R3=1 TL_D3_STX=1 TL_D3_R3_W=2 $e "$W/s3" 40 1 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || :
    m="$m $(sed -n 's/^state_disk3: r3 roots, workers 2 restart MiB a worker \([0-9]*\).*/\1/p' "$W/x.out" | head -1)"
  done
  # shellcheck disable=SC2086
  set -- $m
  if [ $# = 5 ] && [ "$1" = "$2" ] && [ "$1" = "$4" ] && [ $(( $3 - 2 * $1 )) -le 1 ] && [ $(( 2 * $1 - $3 )) -le 1 ] && [ "$5" = 777 ]; then ok "TL_D3_R3_SHARE: MiB a worker unset/25/50/0/MIB=777:$m"
  else bad "TL_D3_R3_SHARE: MiB a worker unset/25/50/0/MIB=777:$m"; fi
}
xrest_runs() {
  share_runs
  prov_runs
  for R in 1 2; do
    for s in 1 2; do
      xrest_one "stager restart R=$R" TL_D3_R3_W=$R
    done
  done
  s=1
  xrest_one "stager restart R=2 TL_D3_R3_STATS=1" TL_D3_R3_W=2 TL_D3_R3_STATS=1
  nl=$(grep -c '^r3: ' "$W/x.out" || :)
  wr=$(grep '^r3: ' "$W/x.out" | grep -cE '[=/][0-9]{16,}' || :)
  if [ "${nl:-0}" -ge 2 ] && [ "${wr:-0}" = 0 ]; then ok "stager restart stats: $nl r3: lines, none wrapped"
  else bad "stager restart stats: ${nl:-0} r3: lines, ${wr:-0} wrapped $(grep -m1 -E '^r3: .*[=/][0-9]{16,}' "$W/x.out" | cut -c1-160 || :)"; fi
  for s in 1 2; do
    xrest_one "stager restart R=2 TL_D3_MERGE_K=1" TL_D3_R3_W=2 TL_D3_MERGE_K=1 TL_V2_RECHECK=1
  done
  for R in 1 2; do
    for s in 1 2; do
      xrest_one "stager restart stream R=$R" TL_D3_R3_W=$R TL_D3X_SETTLE=stream
    done
  done
  for s in 1 2; do
    xrest_one "stager restart stream R=2 TL_D3_MERGE_K=1" TL_D3_R3_W=2 TL_D3_MERGE_K=1 TL_V2_RECHECK=1 TL_D3X_SETTLE=stream
  done
  s=1
  xrest_one "stager restart stream R=2 TL_D3X_LOG=1" TL_D3_R3_W=2 TL_D3X_SETTLE=stream TL_D3X_LOG=1
  xm=$(stx "$W/x.out" merges || :)
  xs=$(stx "$W/x.out" settles || :)
  if grep -q '^X n=[0-9]* q=[0-9]* lag=[0-9]* fin_us=[0-9]* gap_us=[0-9]* ad_us=[0-9]* w=[0-9]* wal=[0-9]* wsl=[0-9]* wns=[0-9]*$' "$W/x.out" && grep -q '^X settle q=[0-9]* wait_ms=[0-9]* merge_ms=0 k=[0-9]* mode=1 w=' "$W/x.out" && [ "${xs:-0}" -ge 1 ] && [ "$(grep -c '^X settle ' "$W/x.out")" -ge "$xs" ] && [ "$(grep -c '^X merge ' "$W/x.out")" -ge "${xm:-0}" ]; then ok "stager X lines: $(grep -c '^X n=' "$W/x.out") entries, $xm merges, $xs settles"
  else bad "stager X lines: merges ${xm:-none} settles ${xs:-none} $(grep -m2 '^X ' "$W/x.out" | tr '\n' ' ')"; fi
  for c in 1 2 4; do
    for mode in merge stream; do
      [ "$c" = 4 ] && [ "$mode" = merge ] && continue
      # merge mode: 3 seeds; stream mode: a restart there streams the
      # finalized layers first, and canary 2 (one published entry late)
      # bites only at a restart with entries still published, which a run
      # has in about one seed in four, so up to 12 seeds, stopping at the
      # first catch
      caught=0; tried=0; ns=3
      [ "$mode" = stream ] && ns=12
      for s in $(seq 1 "$ns"); do
        tried=$s
        "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
        cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
        rx=0
        TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3_R3_XU=64 TL_D3X_SLOW=2 TL_D3S_XCAN=$c TL_D3X_SETTLE=$mode "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
        if [ "$rx" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then caught=$((caught + 1)); fi
        [ "$mode" = stream ] && [ "$caught" -ge 1 ] && break
      done
      [ "$caught" -ge 1 ] && ok "stager restart canary $c ($mode) caught in $caught of $tried seeds" || bad "stager restart canary $c ($mode) not caught in $tried seeds"
    done
  done
}
# The shared index (store/v2.tl v2sx_*; TL_V2_SHX, on by default): merging
# every block with the split mempool process reading, the validator's view
# takes most adopted generations from the stager's banks (inst) and the run
# stays alike; off, no bank and alike. Canaries: 1 a bank's directory record
# off by one (the validator refuses the bank, bad, and stays alike), 2 every
# entry's page off by one with no check (its reads meet wrong pages: the run
# fails or differs).
# TL_D3R_SXOWN=1 (the mempool process's slot reads no bank and the stager
# leaves it out of the bank rule): with the mempool process idle (no split
# prefetch: its slot stays at the open's generation), banks fill only with
# it (idle-own: banks published, at most one in ten skipped, as when the
# validator's own view lags on a loaded host; idle: counted only), busy
# alike too, and canary 3 (the mempool process installs banks all the
# same) caught by its miss check (exit) or a differing run.
# TL_V3_RT_POP=2 populates the account and slot slabs to their budgets at
# the open: alike, and the L line's pop_mib= past TL_V3_RT_POP=1's.
# TL_V2_RDCH=1 (store/v2.tl: a view advance reads again only the index
# chunks the merges rewrote, copies a bank's unchanged ones when it moves
# off a bank): with banks, with TL_D3R_SXOWN=1, without banks and with 2
# (every kept chunk compared with its page, without banks): alike,
# rdch_fail= 0, and without banks rdch_ld= at least 1; 7 (one changed chunk kept as it
# was each load, without banks) caught by an exit or a differing run.
ltv() { grep '^state_disk3 L: ' "$1" | tail -1 | tr ' ' '\n' | sed -n "s/^$2=//p"; }
sxv() { grep '^v2sx ' "$1" | tail -1 | tr ' ' '
' | sed -n "s/^$2=//p"; }
sx_runs() {
"$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
for c in 0 1 2 off idle idle-own own own3 rdch rdch-own rdch-off rdch-chk rdch-can; do
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  e="TL_V2SX_CAN=$c"
  case $c in
  0) e="TL_V2SX_CAN=0 TL_D3_MEM=8" ;;
  off) e="TL_V2_SHX=0" ;;
  idle) e="TL_V3_PF_SPLIT=0" ;;
  idle-own) e="TL_V3_PF_SPLIT=0 TL_D3R_SXOWN=1" ;;
  own) e="TL_D3R_SXOWN=1" ;;
  own3) e="TL_D3R_SXOWN=1 TL_V2SX_CAN=3" ;;
  rdch) e="TL_V2_RDCH=1 TL_D3_MEM=8" ;;
  rdch-own) e="TL_D3R_SXOWN=1 TL_V2_RDCH=1 TL_D3_MEM=8" ;;
  rdch-off) e="TL_V2_SHX=0 TL_V2_RDCH=1 TL_D3_MEM=8" ;;
  rdch-chk) e="TL_V2_SHX=0 TL_V2_RDCH=2 TL_D3_MEM=8" ;;
  rdch-can) e="TL_V2_SHX=0 TL_V2_RDCH=7" ;;
  esac
  rx=0
  # shellcheck disable=SC2086
  env TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3_MERGE_K=1 TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_D3R_LAG=1 $e "$W/s3" "$STEPS" 1 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  same=0; diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null && [ "$(grep -c '^C ' "$W/f.out")" -gt 0 ] && same=1
  t="shared index $e: exit $rx, $(grep '^v2sx ' "$W/x.out" | tail -1 || :)"
  case $c in
  0) if [ "$rx" = 0 ] && [ "$same" = 1 ] && [ "$(sxv "$W/x.out" inst)" -ge 10 ] 2> /dev/null && [ "$(sxv "$W/x.out" bad)" = 0 ]; then ok "$t"; else bad "$t (alike $same)"; fi
    # the memory line's L line (TL_D3_MEM=8): the commits and the
    # validator's minor faults so far, both counted
    lc=$(ltv "$W/x.out" commits); lf=$(ltv "$W/x.out" minflt)
    if [ "${lc:-0}" -ge 1 ] 2> /dev/null && [ "${lf:-0}" -ge 1 ] 2> /dev/null && ltv "$W/x.out" majflt | grep -q '^[0-9][0-9]*$'; then ok "L line: commits=$lc minflt=$lf"; else bad "L line: $(grep '^state_disk3 L: ' "$W/x.out" | tail -1 || :)"; fi ;;
  1) if [ "$rx" = 0 ] && [ "$same" = 1 ] && [ "$(sxv "$W/x.out" bad)" -ge 1 ] 2> /dev/null && [ "$(sxv "$W/x.out" inst)" = 0 ]; then ok "$t (refused)"; else bad "$t (alike $same)"; fi ;;
  2) if [ "$rx" != 0 ] || [ "$same" = 0 ]; then ok "shared index canary 2 caught: exit $rx alike $same"; else bad "shared index canary 2 not caught: $t"; fi ;;
  off) if [ "$rx" = 0 ] && [ "$same" = 1 ] && ! grep -q '^v2sx ' "$W/x.out"; then ok "$t (alike, no bank)"; else bad "$t (alike $same)"; fi ;;
  idle) if [ "$rx" = 0 ] && [ "$same" = 1 ]; then ok "$t (alike)"; else bad "$t (alike $same)"; fi ;;
  idle-own|own) if [ "$rx" = 0 ] && [ "$same" = 1 ] && [ "$(sxv "$W/x.out" inst)" -ge 10 ] 2> /dev/null && [ "$(sxv "$W/x.out" pub)" -ge 20 ] 2> /dev/null && [ "$(( $(sxv "$W/x.out" skip) * 10 ))" -le "$(sxv "$W/x.out" pub)" ] 2> /dev/null && [ "$(sxv "$W/x.out" bad)" = 0 ]; then ok "$t (alike)"; else bad "$t (alike $same)"; fi ;;
  own3) if [ "$rx" != 0 ] || [ "$same" = 0 ]; then ok "shared index canary 3 caught: exit $rx alike $same"; else bad "shared index canary 3 not caught: $t"; fi ;;
  rdch|rdch-own|rdch-off|rdch-chk)
    # the view advances reload only the chunks the merges rewrote (store/v2.tl
    # TL_V2_RDCH): alike, some loads kept chunks, none failed
    t="$t $(grep '^state_disk3 L: ' "$W/x.out" | tail -1 | tr ' ' '\n' | grep '^rdch_' | tr '\n' ' ' || :)"
    # With banks (rdch, rdch-own) the validator may install a bank at every
    # advance (whether one is ready in time varies run to run; the mempool
    # process's private loads are not on the L line), so those need only
    # alike and no failed load; without banks (rdch-off, rdch-chk, which
    # compares every kept chunk with its page) some loads must keep chunks.
    ld=1; case $c in rdch|rdch-own) ld=0 ;; esac
    if [ "$rx" = 0 ] && [ "$same" = 1 ] && [ "$(ltv "$W/x.out" rdch_ld)" -ge "$ld" ] 2> /dev/null && [ "$(ltv "$W/x.out" rdch_fail)" = 0 ]; then ok "$t (alike)"; else bad "$t (alike $same)"; fi ;;
  rdch-can) if [ "$rx" != 0 ] || [ "$same" = 0 ]; then ok "changed-chunk canary (TL_V2_RDCH=7) caught: exit $rx alike $same"; else bad "changed-chunk canary (TL_V2_RDCH=7) not caught: $t"; fi ;;
  esac
done
# TL_V3_RT_POP=2 at a 512 MiB budget: the account and slot slabs present
# to their budgets at the open (pop_mib= on the L line well past the
# windows TL_V3_RT_POP=1 keeps), the runs alike
pm=""
for pp in 1 2; do
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  env TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=512 TL_V3_RT_POP=$pp TL_D3_MEM=8 "$W/s3" "$STEPS" 1 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  same=0; diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null && same=1
  pm="$pm $rx/$same/$(ltv "$W/x.out" pop_mib)"
done
set -- $pm
p1=$(echo "$1" | cut -d/ -f3); p2=$(echo "$2" | cut -d/ -f3)
if [ "$1" = "0/1/$p1" ] && [ "$2" = "0/1/$p2" ] && [ "$p2" -ge $((p1 + 300)) ] 2> /dev/null; then ok "record table populated to its budget: pop_mib $p1 -> $p2, alike"; else bad "record table populated to its budget: exit/alike/pop_mib$pm"; fi
}
if [ -n "${SX_ONLY:-}" ]; then
  sx_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
if [ -n "${EVICT_ONLY:-}" ]; then
  evict_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
if [ -n "${PROV_ONLY:-}" ]; then
  share_runs
  prov_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
if [ -n "${XREST_ONLY:-}" ]; then
  xrest_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
if [ -n "${FEED_ONLY:-}" ]; then
  feed_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]; exit
fi
if [ -n "${KID_ONLY:-}" ]; then
  kid_runs
  chunk_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
if [ -n "${PWCH_ONLY:-}" ]; then
  chunk_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
if [ -n "${PIPE_ONLY:-}" ]; then
  pipe_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
# reveal ahead (TL_D3_R3_RVA=1): the block-begin prefetch's keys
# (src-tl/tests/d3pf_front.tl before every block, TL_V3_PF) go to r3 as
# reveal-only hints (store/r3.tl r3_hint). Every G, E, R and C line as the
# same run's with TL_D3_R3_RVA=0 and as full mode's, with the hot nonce
# tables' check (TL_D3H_CHECK=1), at 1, 2 and 4 workers, with r3's
# read-ahead (TL_D3_R3_PF=1), the 1 MiB budget and merges every block, and
# under the stager (TL_V3_PF=4) with restarts past a budget; the r3: line
# (TL_D3_R3_STATS=1) counts hints sent and walked (hn=) with it, none
# without; inline r3 (TL_D3_R3_W=0) sends none.
rva_runs() {
  local e s rva rx r0 hn h0 want
  for e in "TL_D3_R3_W=1 TL_V3_PF=2" "TL_D3_R3_W=4 TL_V3_PF=2 TL_D3_R3_PF=1" "TL_D3_R3_W=4 TL_V3_PF=2 TL_V3_RT_MIB=1 TL_D3_MERGE_K=1 TL_V2_RECHECK=1" "TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_PF=4 TL_D3_R3_PF=1" "TL_D3_R3_W=4 TL_D3_STX=1 TL_V3_PF=4 TL_D3_R3_XU=1500 TL_D3_MERGE_K=1" "TL_D3_R3_W=0 TL_V3_PF=2"; do
    for s in 1 2; do
      "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
      r0=""
      for rva in 0 1; do
        cp --sparse=always "$W/a.v2" "$W/v.v2"; rm -f "$W/v.v2.wal"
        rx=0
        # shellcheck disable=SC2086
        env TL_D3_R3=1 TL_D3_R3_STATS=1 TL_D3H_CHECK=1 TL_D3_R3_RVA=$rva $e "$W/s3" "$STEPS" "$s" 0 16 "$W/v.v2" 1 < "$W/g.lines" > "$W/v$rva.out" 2>&1 || rx=$?
        r0="$r0/$rx"
      done
      # hints sent / walked / their reveals over every r3: line (each
      # counts since the last)
      hn=$(sed -n 's/^r3: .* hn=\([0-9]*\)\/[0-9]*\/\([0-9]*\)\/\([0-9]*\).*/\1 \2 \3/p' "$W/v1.out" | awk '{ a += $1; b += $2; c += $3 } END { print a + 0, b + 0, c + 0 }')
      h0=$(grep -c '^r3: .* hn=' "$W/v0.out" || :)
      # shellcheck disable=SC2086
      set -- $hn
      case "$e" in
        *R3_W=0*) want=$([ "$1" = 0 ] && [ "$h0" = 0 ] && echo y || :) ;;
        *) want=$([ "$1" -gt 0 ] && [ "$2" -gt 0 ] && [ "$h0" = 0 ] && echo y || :) ;;
      esac
      if [ "$r0" = /0/0 ] && [ -n "$want" ] && diff <(grep '^[GERC] ' "$W/v0.out") <(grep '^[GERC] ' "$W/v1.out") > "$W/diff"; then
        cmp_runs "rva $e seed $s (as with RVA=0; hints sent $1, walked $2, their reveals $3)" "$W/f.out" "$W/v1.out"
      else bad "rva $e seed $s: exit $r0, hints sent/walked/reveals $hn (RVA=0 lines with hn= $h0), $(head -3 "$W/diff" | tr '\n' ' ') $(grep -m1 'state_disk3: r3 failed\|r3: a publish' "$W/v1.out" || :)"; fi
    done
  done
}
if [ -n "${RVA_ONLY:-}" ]; then
  rva_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
# the nonce runs with destroys (part b, below): the store with the ring
# (h.v2, d2.bin) made first; DESTROYS_ONLY=SEEDS runs only these, for those
# seeds (bugrev/d3h_owner_wipe), and NS is STEPS * 10 as there
destroy_runs() {
for s in "$@"; do
  cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  rf=0; rh=0
  "$W/sf" "$NS" "$s" 0 16 "$W/d2.bin" 1 2 400 < "$W/g.lines" > "$W/f.out" || rf=$?
  TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" "$s" 0 16 "$W/i.v2" 1 2 400 < "$W/g.lines" > "$W/h.out" || rh=$?
  if [ "$rf/$rh" = 0/0 ]; then cmp_runs "nonce seed $s with destroys ($(grep -c ' off 12' "$W/h.out" || :) off-12 lines)" "$W/f.out" "$W/h.out"
  else bad "nonce seed $s with destroys: exit full=$rf disk3=$rh: $(grep '^state_disk3: nonce' "$W/h.out" | tail -n 1)"; fi
done
}
if [ -n "${DESTROYS_ONLY:-}" ]; then
  NS=$((STEPS * 10))
  cp "$W/d1.bin" "$W/d2.bin"
  python3 -I tests/node/state_disk3/nonce_dump.py "$W/d2.bin" 400 3
  TL_V2_BUCKET=16 "$W/dt2" import "$W/h.v2" "$W/d2.bin" < "$W/g.lines" > /dev/null
  # shellcheck disable=SC2086
  destroy_runs $DESTROYS_ONLY
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
# The Nonce precompile's storage as one packed run (store/v2.tl v2nr_,
# TL_V2_NRUN; docs/engine/disk3.md 11): over a store with slot preimages
# whose precompile holds the ring (hp.v2), the nonce workload in-line
# (seed 1) and under the stager (seed 3, and seed 2's destroys of the
# precompile) with the run off (0) and packed (1), each merging every
# block and every 32 (TL_D3_MERGE_K), every merge rebuilding its dirty
# buckets from the pages (TL_V2_RECHECK=1), every page written decoded
# back (TL_V2_NRUN_CHECK=1) and every nonce answer checked
# (TL_D3H_CHECK=1): every G, E, R and C line as full mode's, and the
# store's state afterwards (db state of the precompile) the same in both
# arms though their pages differ; arm 1 must rewrite runs (the X mstat
# lines, TL_D3X_LOG=1). Then arm 1 killed (SIGKILL) and reopened: it
# starts at a commit and passes.
# NRUN_ONLY=1: only these.
NA=0x4e4f4e4345000000000000000000000000000000
nrun_runs() {
  cp "$W/d1.bin" "$W/d3.bin"
  python3 -I tests/node/state_disk3/nonce_dump.py "$W/d3.bin" 400 3
  TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$W/dt2" import "$W/hp.v2" "$W/d3.bin" < "$W/g.lines" > /dev/null
  for sm in "1 1 0" "3 1 1" "2 2 1"; do
    read -r s m st <<< "$sm"
    "$W/sf" "$NS" "$s" 0 16 "$W/d3.bin" 1 "$m" 400 < "$W/g.lines" > "$W/f.out" || bad "nrun seed $s: full run exit $?"
    X=""; [ "$st" = 1 ] && X="TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1"
    for K in 1 32; do
      for N in 0 1; do
        cp --sparse=always "$W/hp.v2" "$W/r$N.v2"; rm -f "$W/r$N.v2.wal"
        rh=0
        # shellcheck disable=SC2086
        env $X TL_V2_NRUN=$N TL_V2_NRUN_CHECK=1 TL_D3_MERGE_K=$K TL_V2_RECHECK=1 TL_D3H_CHECK=1 TL_V3_RT_MIB=1 TL_D3X_LOG=1 "$W/s3" "$NS" "$s" 0 16 "$W/r$N.v2" 1 "$m" 400 < "$W/g.lines" > "$W/r$N.out" 2>&1 || rh=$?
        t="nrun $N seed $s mode $m stager $st merge every $K"
        if [ "$rh" = 0 ]; then cmp_runs "$t" "$W/f.out" "$W/r$N.out"; else bad "$t: exit $rh: $(grep -m1 'state_disk3' "$W/r$N.out")"; fi
        "$W/dt2" db-state "$W/r$N.v2" "$NA" 1000000 > "$W/r$N.json" 2>&1 || bad "$t: db state exit $?"
      done
      if cmp -s "$W/r0.json" "$W/r1.json"; then ok "nrun seed $s mode $m merge every $K: db state of the precompile alike in arms 0 and 1 ($(wc -c < "$W/r0.json") bytes)"
      else bad "nrun seed $s mode $m merge every $K: db state differs between arms"; fi
      w1=$(grep '^X mstat' "$W/r1.out" | sed -n 's/.* nr_runs=\([0-9]*\).*/\1/p' | awk '{s+=$1} END {print s+0}')
      if [ "$w1" -ge 1 ]; then ok "nrun seed $s merge every $K: arm 1 rewrote $w1 runs"
      else bad "nrun seed $s merge every $K: arm 1 rewrote no run"; fi
    done
  done
  "$W/sf" "$STEPS" 2 0 16 "$W/d3.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  for ms in 300 900; do
    cp --sparse=always "$W/hp.v2" "$W/r1.v2"; rm -f "$W/r1.v2.wal"
    TL_V2_NRUN=1 TL_D3_MERGE_K=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 "$W/s3" "$STEPS" 2 0 16 "$W/r1.v2" 1 < "$W/g.lines" > /dev/null 2>&1 & kp=$!
    sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
    rk=0
    TL_V2_NRUN=1 TL_V2_NRUN_CHECK=1 TL_D3_MERGE_K=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 "$W/s3" "$STEPS" 99 0 16 "$W/r1.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
    g=$(sed -n 's/^G //p' "$W/k.out")
    if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$(sed -n 's/^G //p' "$W/f.out")" ] || grep -q "^C [0-9]* $g\$" "$W/f.out" || grep -q "^R [Zz] [0-9]* $g " "$W/f.out"; }; then
      ok "nrun 1: killed at $ms ms, reopened at a commit and passes"
    else bad "nrun 1: killed at $ms ms, reopen exit $rk root $g: $(head -c 200 "$W/k.out" | tr '\n' ' ')"; fi
  done
}
# The Nonce precompile's storage in its own database (TL_D3_NDB=1,
# node/state_disk3_ndb.tl; docs/engine/ndb.md): over the store whose
# precompile holds the ring (hp.v2, as nrun_runs makes it), the nonce
# workload under r3 and the stager (seeds 1 and 3, seed 2 with destroys of
# the precompile), merging every block and every 32 blocks, every merge
# re-rooted from its leaves (TL_V2_RECHECK=1) and checkpointing NDB
# (TL_NDB_CK=1): every G/E/R/C line as full mode's, the first open copying
# the owner out of v2 and every later one loading NDB's checkpoint and WAL;
# with the node's r3 knobs the root worker's relay must not take (r3's
# read-ahead TL_D3_R3_PF=1, alone and in a bench arm's knobs) alike too;
# then killed at 300 and 900 ms and reopened at a commit; the canary
# TL_NDB_CAN=1 (a checkpoint that names its block plus one) refused at the
# reopen ("ndb refused at open"); an NDB datadir opened with
# TL_D3_NDB=0 refused; the default (TL_D3_NDB unset): on under the
# stager, off without it; and destroys of the precompile inside one block,
# then a write or the close, as full mode and TL_D3_NDB=0.
# NDB_ONLY=1: only these.
ndb_runs() {
  cp "$W/d1.bin" "$W/d3.bin"
  python3 -I tests/node/state_disk3/nonce_dump.py "$W/d3.bin" 400 3
  TL_V2_PREIMAGES=1 TL_V2_BUCKET=16 "$W/dt2" import "$W/hp.v2" "$W/d3.bin" < "$W/g.lines" > /dev/null
  X="TL_D3_NDB=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V2_RECHECK=1 TL_NDB_CK=1 TL_V3_RT_MIB=1"
  for sm in "1 1" "3 1" "2 2"; do
    read -r s m <<< "$sm"
    "$W/sf" "$NS" "$s" 0 16 "$W/d3.bin" 1 "$m" 400 < "$W/g.lines" > "$W/f.out" || bad "ndb seed $s: full run exit $?"
    for K in 1 32; do
      cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
      rh=0
      # shellcheck disable=SC2086
      env $X TL_D3_MERGE_K=$K "$W/s3" "$NS" "$s" 0 16 "$W/n.v2" 1 "$m" 400 < "$W/g.lines" > "$W/n.out" 2>&1 || rh=$?
      t="ndb seed $s mode $m merge every $K"
      if [ "$rh" = 0 ]; then cmp_runs "$t" "$W/f.out" "$W/n.out"; else bad "$t: exit $rh: $(grep -m1 'state_disk3' "$W/n.out")"; fi
      if grep -q '^state_disk3: ndb on' "$W/n.out"; then ok "$t: NDB on"; else bad "$t: no ndb line"; fi
      # the same datadir again: the open loads the checkpoint and the WAL
      rh=0
      # shellcheck disable=SC2086
      env $X TL_D3_MERGE_K=$K "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/n2.out" 2>&1 || rh=$?
      if [ "$rh" = 0 ]; then ok "$t: reopened from NDB's checkpoint and WAL"; else bad "$t: reopen exit $rh: $(grep -m1 'state_disk3' "$W/n2.out")"; fi
    done
  done
  # the node's r3 knobs, which the root worker's relay inherits and sets
  # back to r3's defaults: with r3's read-ahead (TL_D3_R3_PF=1) the first
  # open was refused (40, the relay's engine failed its base), alone and
  # in a bench arm's knobs; alike, NDB on, and the reopen loads
  "$W/sf" "$NS" 1 0 16 "$W/d3.bin" 1 1 400 < "$W/g.lines" > "$W/f.out" || bad "ndb knobs: full run exit $?"
  for e in "TL_D3_R3_PF=1" "TL_V3_PF=4 TL_V3_PF_BLK=1 TL_V3_PF_MEMO=1 TL_D3_R3_PF=1 TL_D3_R3_W=8 TL_D3_R3_PROV=0 TL_D3_R3_SPLIT=1 TL_D3_R3_TAIL=1"; do
    cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
    t="ndb seed 1 with $e"
    rh=0
    # shellcheck disable=SC2086
    env TL_D3_NDB=1 TL_D3_R3=1 TL_D3_STX=1 TL_V3_RT_MIB=1 TL_D3_MERGE_K=1 $e "$W/s3" "$NS" 1 0 16 "$W/n.v2" 1 1 400 < "$W/g.lines" > "$W/n.out" 2>&1 || rh=$?
    if [ "$rh" = 0 ]; then cmp_runs "$t" "$W/f.out" "$W/n.out"; else bad "$t: exit $rh: $(grep 'state_disk3: ndb' "$W/n.out" | grep -v token | head -3 | tr '\n' ' ')"; fi
    if grep -q '^state_disk3: ndb on' "$W/n.out"; then ok "$t: NDB on"; else bad "$t: no ndb line"; fi
    rh=0
    # shellcheck disable=SC2086
    env TL_D3_NDB=1 TL_D3_R3=1 TL_D3_STX=1 TL_V3_RT_MIB=1 TL_D3_MERGE_K=1 $e "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/n2.out" 2>&1 || rh=$?
    if [ "$rh" = 0 ]; then ok "$t: reopened from NDB's checkpoint and WAL"; else bad "$t: reopen exit $rh: $(grep -m1 'state_disk3' "$W/n2.out")"; fi
  done
  "$W/sf" "$STEPS" 2 0 16 "$W/d3.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  for ms in 300 900; do
    cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
    # shellcheck disable=SC2086
    env $X TL_D3_MERGE_K=1 "$W/s3" "$STEPS" 2 0 16 "$W/n.v2" 1 < "$W/g.lines" > /dev/null 2>&1 & kp=$!
    sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
    rk=0
    # shellcheck disable=SC2086
    env $X TL_D3_MERGE_K=1 "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
    g=$(sed -n 's/^G //p' "$W/k.out")
    if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$(sed -n 's/^G //p' "$W/f.out")" ] || grep -q "^C [0-9]* $g\$" "$W/f.out" || grep -q "^R [Zz] [0-9]* $g " "$W/f.out"; }; then
      ok "ndb: killed at $ms ms, reopened at a commit and passes"
    else bad "ndb: killed at $ms ms, reopen exit $rk root $g: $(head -c 200 "$W/k.out" | tr '\n' ' ')"; fi
  done
  # the default cadence (TL_NDB_CK=8): merges every block, then a reopen
  # whose load names a checkpoint generation of at least 8
  cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
  Y="TL_D3_NDB=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1"
  # shellcheck disable=SC2086
  env $Y TL_D3_MERGE_K=1 "$W/s3" "$NS" 1 0 16 "$W/n.v2" 1 1 400 < "$W/g.lines" > "$W/n.out" 2>&1 || bad "ndb cadence run: exit $?"
  # shellcheck disable=SC2086
  env $Y TL_D3_MERGE_K=1 "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/n2.out" 2>&1 || bad "ndb cadence reopen: exit $?"
  cg=$(sed -n 's/^state_disk3: ndb loaded checkpoint \([0-9]*\) .*/\1/p' "$W/n2.out" | head -1)
  if [ "${cg:-0}" -ge 8 ]; then ok "ndb: checkpoints at the default cadence (generation $cg at the reopen)"
  else bad "ndb: no checkpoint at the default cadence (generation ${cg:-none} at the reopen)"; fi
  # the canary: a checkpoint one block off must be refused at the reopen
  cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
  # shellcheck disable=SC2086
  env $X TL_D3_MERGE_K=1 TL_NDB_CAN=1 "$W/s3" "$STEPS" 2 0 16 "$W/n.v2" 1 < "$W/g.lines" > /dev/null 2>&1 || :
  rk=0
  # shellcheck disable=SC2086
  env $X TL_D3_MERGE_K=1 "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
  if [ "$rk" != 0 ] && grep -q 'ndb refused at open' "$W/k.out"; then ok "ndb canary 1 (a checkpoint one block off) refused at the reopen (exit $rk)"
  else bad "ndb canary 1 not caught: exit $rk: $(grep -m1 'state_disk3' "$W/k.out")"; fi
  # an NDB datadir opened without NDB: refused
  cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
  # shellcheck disable=SC2086
  env $X TL_D3_MERGE_K=1 "$W/s3" "$STEPS" 2 0 16 "$W/n.v2" 1 < "$W/g.lines" > /dev/null 2>&1 || :
  rk=0
  TL_D3_NDB=0 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
  if [ "$rk" != 0 ]; then ok "ndb: an NDB datadir opened with TL_D3_NDB=0 is refused (exit $rk)"
  else bad "ndb: an NDB datadir opened with TL_D3_NDB=0"; fi
  # TL_D3_NDB's default: off without the stager (TL_D3_STX unset), so the
  # NDB datadir is refused there too; on under it (TL_D3_NDB unset), where
  # the same datadir reopens
  rk=0
  TL_D3_R3=1 TL_D3_R3_W=2 "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
  if [ "$rk" != 0 ] && ! grep -q '^state_disk3: ndb on' "$W/k.out"; then ok "ndb: off by default without the stager, the NDB datadir refused (exit $rk)"
  else bad "ndb: an NDB datadir opened without the stager: exit $rk"; fi
  rk=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
  if [ "$rk" = 0 ] && grep -q '^state_disk3: ndb on' "$W/k.out"; then ok "ndb: on by default under the stager, the NDB datadir reopens"
  else bad "ndb: default under the stager: exit $rk: $(grep -m1 'state_disk3' "$W/k.out")"; fi
  # a fresh datadir under the stager with TL_D3_NDB unset: NDB on, as full mode
  "$W/sf" "$NS" 2 0 16 "$W/d3.bin" 1 1 400 < "$W/g.lines" > "$W/f.out" || bad "ndb default: full run exit $?"
  cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
  rh=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1 TL_D3_MERGE_K=1 "$W/s3" "$NS" 2 0 16 "$W/n.v2" 1 1 400 < "$W/g.lines" > "$W/n.out" 2>&1 || rh=$?
  if [ "$rh" = 0 ]; then cmp_runs "ndb seed 2 by default under the stager" "$W/f.out" "$W/n.out"; else bad "ndb default: exit $rh: $(grep -m1 'state_disk3' "$W/n.out")"; fi
  if grep -q '^state_disk3: ndb on' "$W/n.out"; then ok "ndb seed 2 by default under the stager: NDB on"; else bad "ndb seed 2 by default under the stager: no ndb line"; fi
  # destroys of the precompile inside one block (the driver's nonce 3: one
  # block in 32 destroys it as its last op, half of them writing it again
  # right after, so r3 sends the wipe before a write or at the close):
  # every G/E/R/C line as full mode's and as the same run's with
  # TL_D3_NDB=0, NDB's WAL holding blocks of both kinds
  # (ndb_wal_wipes.py), and the datadir reopened from its checkpoint and WAL
  Z="TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1 TL_D3_MERGE_K=1"
  for s in 2 4; do
    t="ndb seed $s destroys in one block"
    "$W/sf" "$NS" "$s" 0 16 "$W/d3.bin" 1 3 400 < "$W/g.lines" > "$W/f.out" || bad "$t: full run exit $?"
    for nd in 0 1; do
      cp --sparse=always "$W/hp.v2" "$W/n.v2"; rm -f "$W/n.v2.wal" "$W/n.v2.ndbw" "$W/n.v2.ndbc0" "$W/n.v2.ndbc1"
      rh=0
      # shellcheck disable=SC2086
      env $Z TL_D3_NDB=$nd "$W/s3" "$NS" "$s" 0 16 "$W/n.v2" 1 3 400 < "$W/g.lines" > "$W/n$nd.out" 2>&1 || rh=$?
      [ "$rh" = 0 ] || bad "$t: TL_D3_NDB=$nd exit $rh: $(grep -m1 'state_disk3' "$W/n$nd.out")"
    done
    cmp_runs "$t: NDB as full mode" "$W/f.out" "$W/n1.out"
    cmp_runs "$t: NDB as TL_D3_NDB=0" "$W/n0.out" "$W/n1.out"
    wl=$(python3 -I tests/node/state_disk3/ndb_wal_wipes.py "$W/n.v2.ndbw")
    dw=$(echo "$wl" | sed -n 's/.*destroy-then-write \([0-9]*\).*/\1/p')
    dc=$(echo "$wl" | sed -n 's/.*destroy-then-close \([0-9]*\).*/\1/p')
    if [ "${dw:-0}" -gt 0 ] && [ "${dc:-0}" -gt 0 ]; then ok "$t: $wl"; else bad "$t: not both kinds: $wl"; fi
    rh=0
    # shellcheck disable=SC2086
    env $Z TL_D3_NDB=1 "$W/s3" "$STEPS" 99 0 16 "$W/n.v2" 1 < "$W/g.lines" > "$W/n2.out" 2>&1 || rh=$?
    if [ "$rh" = 0 ] && grep -q '^state_disk3: ndb loaded checkpoint' "$W/n2.out"; then ok "$t: reopened from NDB's checkpoint and WAL"
    else bad "$t: reopen exit $rh: $(grep -m1 'state_disk3' "$W/n2.out")"; fi
  done
}
if [ -n "${NDB_ONLY:-}" ]; then
  NS=$((STEPS * 10))
  ndb_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
if [ -n "${NRUN_ONLY:-}" ]; then
  NS=$((STEPS * 10))
  nrun_runs
  echo "state_disk3: $PASS passed, $FAIL failed"
  [ "$FAIL" = 0 ]
  exit
fi
part() { [ -z "${PART:-}" ] || [ "$PART" = "$1" ]; }
# helpers more than one part uses
pfline() { grep '^state_disk3: pf blocks ' "$1" | tail -1; }
[ -n "${PART:-}" ] || pipe_runs

if part a; then
KU_SEEDS=0
for s in $(seq 1 "$SEEDS"); do
  cp --sparse=always "$W/a.v2" "$W/b.v2"; rm -f "$W/b.v2.wal" "$W/b.v2.ndbw" "$W/b.v2.ndbc0" "$W/b.v2.ndbc1"
  rf=0; rd=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  "$W/s3" "$STEPS" "$s" 0 16 "$W/b.v2" 1 < "$W/g.lines" > "$W/d.out" || rd=$?
  if [ "$rf/$rd" = 0/0 ]; then ok "seed $s: both runs pass their own checks"; else bad "seed $s: exit full=$rf disk3=$rd"; fi
  [ "$(sed -n 's/^G //p' "$W/d.out")" = "$ROOT" ] && ok "seed $s: disk3 start root = store root" || bad "seed $s: disk3 start root"
  cmp_runs "seed $s" "$W/f.out" "$W/d.out"
  # one root per block: the pipeline phase's blocks finalized from the
  # batch v2 kept when they were sealed (all 48 in every seed run)
  k=$(sed -n 's/^K //p' "$W/d.out")
  [ -n "$k" ] && [ "$k" -ge 40 ] && ok "seed $s: $k of 48 pipelined blocks finalized from kept roots" || bad "seed $s: kept-root finalizations $k"
  # a storage check in the pipeline phase that reads the finalized
  # store's slots (node/state_disk3.tl d3_stored_left and d3_any_stored:
  # zeroed slots on the path, or a stored root v2 left unknown) skips the
  # kept layers, all on the path, and pops none of them (the "KU <checks>
  # <pops>" line): the chain of kept roots goes on after it
  ku=$(sed -n 's/^KU //p' "$W/d.out"); ku_n=${ku% *}; ku_p=${ku#* }
  if [ -n "$ku" ] && [ "$ku_p" = 0 ]; then
    ok "seed $s: $ku_n finalized-store storage checks in the pipeline phase, no kept layer popped"
    [ "$ku_n" -gt 0 ] && KU_SEEDS=$((KU_SEEDS + 1))
  else bad "seed $s: the pipeline phase popped kept layers: KU '$ku', K $k"; fi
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
# how many seeds' pipeline phases checked the finalized store's slots: few
# do (one of 16 seeds at 400 steps), so a short run may have none, and the
# per-seed verdict above then holds for no such check
echo "note $KU_SEEDS of $SEEDS seeds checked the finalized store's slots in the pipeline phase"

# eviction (store/v3_rt.tl v3t_evict, at commits over the budget): with a
# 1 MiB budget the runs stay alike, each seed evicts at least once, and the
# memory line (TL_D3_MEM=1: every idle pass) ends with the latest pass's
# pinned entries and the passes skipped
for s in 1 2; do
  cp --sparse=always "$W/a.v2" "$W/e.v2"; rm -f "$W/e.v2.wal"
  rf=0; re=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
  TL_D3_MEM=1 TL_V3_RT_MIB=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/e.v2" 1 < "$W/g.lines" > "$W/e.out" || re=$?
  ne=$(grep -c '^state_disk3: evicted ' "$W/e.out" || :)
  nm=$(grep -cE '^state_disk3 mem: .* pinned [0-9]+ skipped [0-9]+$' "$W/e.out" || :)
  if [ "$rf/$re" = 0/0 ] && [ "$ne" -ge 1 ] && [ "$nm" -ge 1 ]; then cmp_runs "evict seed $s ($ne evictions, $nm memory lines)" "$W/f.out" "$W/e.out"
  else bad "evict seed $s: exit full=$rf disk3=$re, $ne evictions, $nm memory lines"; fi
done

# prefetch (node/state_disk3_pfb.tl, TL_V3_PF; src-tl/tests/d3pf_front.tl
# prefetches keys the workload uses before every block): alike with full
# mode, with the table's 1 MiB budget too; it fills entries, and the reads
# that miss at execution drop against the same run without it (TL_V3_PF=3
# only counts). A prefetch never changes a result, only when a read
# happens. The canary (TL_V3_PF=8: every prefetched slot filled zero, as if
# the store's value were dropped) must not pass: the reads use the entries
# the prefetch fills.
for s in 1 2; do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  for mib in 0 1; do
    for pf in 3 2; do
      cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
      rp=0
      if [ "$mib" = 1 ]; then
        TL_V3_PF=$pf TL_V3_RT_MIB=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/p$pf.out" || rp=$?
      else
        TL_V3_PF=$pf "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/p$pf.out" || rp=$?
      fi
      [ "$rp" = 0 ] || bad "prefetch seed $s mib $mib TL_V3_PF=$pf: exit $rp"
    done
    cmp_runs "prefetch seed $s mib $mib" "$W/f.out" "$W/p2.out"
    l3=$(pfline "$W/p3.out"); l2=$(pfline "$W/p2.out")
    # "... filled a/s FA/FS misses a/s MA/MS ..."
    fill=$(echo "$l2" | sed -n 's/.* filled a\/s \([0-9]*\)\/\([0-9]*\) .*/\1 \2/p')
    m2=$(echo "$l2" | sed -n 's/.* misses a\/s \([0-9]*\)\/\([0-9]*\) .*/\1 \2/p')
    m3=$(echo "$l3" | sed -n 's/.* misses a\/s \([0-9]*\)\/\([0-9]*\) .*/\1 \2/p')
    set -- $fill $m2 $m3 0 0 0 0 0 0
    if [ -n "$fill" ] && [ $(($1 + $2)) -gt 0 ] && [ $(($3 + $4)) -lt $(($5 + $6)) ]; then
      ok "prefetch seed $s mib $mib: filled a/s $1/$2, misses a/s $3/$4 (without: $5/$6)"
    else bad "prefetch seed $s mib $mib: counters [$l2] vs [$l3]"; fi
  done
done
cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
rc8=0
TL_V3_PF=8 "$W/s3" "$STEPS" 1 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/p8.out" 2>&1 || rc8=$?
"$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
if [ "$rc8" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/p8.out") > /dev/null; then
  ok "prefetch canary (slots filled zero) caught: exit $rc8"
else bad "prefetch canary not caught"; fi

# admission's prefetch (TL_SPLITVAL=1 maps the side table, store/v3_pf.tl;
# TL_V3_PF_SPLIT=1: src-tl/tests/d3pf_front.tl forks a child that reads as
# the split mempool process does, st_fork_rd 3, and before every block
# reads the keys that block's draw names ahead into the side table,
# node/state_disk3_pfb.tl's d3pf_admit_list): alike with full mode, with
# the block's batch asking the side table first (TL_V3_PF_BLK=1: its keys
# answered there need no read) or no batch at all (0: the execution-time
# misses ask it), with the 1 MiB budget too. The side table must answer
# (side batch, or side a/s at execution) and the store reads at execution
# (store a/s) drop against TL_V3_PF=3's. The canary (TL_V3_PF=9: the side table's rule
# not applied, entries of older views taken) must not pass in every seed.
for s in 1 2; do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
  TL_V3_PF=3 "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/p3.out" || :
  m3=$(pfline "$W/p3.out" | sed -n 's/.* store a\/s \([0-9]*\)\/\([0-9]*\).*/\1 \2/p')
  for blk in 1 0; do
    for mib in 0 1; do
      cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
      rp=0
      if [ "$mib" = 1 ]; then
        TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_V3_PF_BLK=$blk TL_V3_RT_MIB=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/ps.out" || rp=$?
      else
        TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_V3_PF_BLK=$blk "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/ps.out" || rp=$?
      fi
      t="admission prefetch seed $s blk $blk mib $mib"
      [ "$rp" = 0 ] || bad "$t: exit $rp"
      cmp_runs "$t" "$W/f.out" "$W/ps.out"
      l=$(pfline "$W/ps.out")
      # "... store a/s SA/SS side a/s XA/XS side batch B batch reads R ..."
      v=$(echo "$l" | sed -n 's/.* store a\/s \([0-9]*\)\/\([0-9]*\) side a\/s \([0-9]*\)\/\([0-9]*\) side batch \([0-9]*\) batch reads \([0-9]*\) .*/\1 \2 \3 \4 \5 \6/p')
      set -- ${v:-x x x x x x} ${m3:-x x}
      if [ "$1" != x ] && [ "$7" != x ] && grep -q '^state_disk3: adm pf txs ' "$W/ps.out" && [ $(($3 + $4 + $5)) -gt 0 ] && [ $(($1 + $2)) -lt $(($7 + $8)) ]; then
        ok "$t: side a/s $3/$4, side batch $5, batch reads $6, store reads at execution $1/$2 (without: $7/$8)"
      else bad "$t: counters [$l] vs misses [$m3]"; fi
    done
  done
done
caught=0
for s in 1 2 3; do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/p.v2"; rm -f "$W/p.v2.wal"
  rc9=0
  TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=9 TL_V3_RT_MIB=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/p.v2" 1 < "$W/g.lines" > "$W/p9.out" 2>&1 || rc9=$?
  if [ "$rc9" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/p9.out") > /dev/null; then caught=$((caught + 1)); fi
done
[ "$caught" -ge 1 ] && ok "admission prefetch canary (the side table's rule not applied) caught in $caught of 3 seeds" || bad "admission prefetch canary not caught"

# restart: the last disk3 run's store holds its last commit; reopened, it
# starts there and a second workload passes the run's own checks (the
# store's root after every commit the head's)
LAST=$(grep '^C ' "$W/d.out" | tail -1 | awk '{ print $3 }')
r2=0
"$W/s3" "$STEPS" 99 0 16 "$W/b.v2" 1 < "$W/g.lines" > "$W/d2.out" || r2=$?
[ "$(sed -n 's/^G //p' "$W/d2.out")" = "$LAST" ] && ok "restart: reopened v2 store root = last commit" || bad "restart: reopened root $(sed -n 's/^G //p' "$W/d2.out") want $LAST"
if [ "$r2" = 0 ]; then ok "restart: the second workload passes"; else bad "restart: exit disk3=$r2"; fi

# no preimages: alike, or exit 97 at a storage check that needs them
for s in 1 2; do
  cp --sparse=always "$W/n.v2" "$W/c.v2"; rm -f "$W/c.v2.wal" "$W/c.v2.ndbw" "$W/c.v2.ndbc0" "$W/c.v2.ndbc1"
  rf=0; rn=0
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || rf=$?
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
# r3 (TL_D3_R3=1, node/state_disk3_r3.tl): roots through W2's streaming
# root engine (store/r3.tl) over the store's provider (store/v3_r3p.tl),
# inline and with 1 and 4 forked workers, the store under given roots
# (store/v2_wal.tl: v2 roots nothing on the block path): every G, E, R and C
# line alike per seed; at least 40 of the 48 pipelined blocks kept at their
# seal with r3's root and storage roots and finalized from the kept layer
# (K, kept); every block finalized from staging closed again in r3 and its
# root checked against the one it was sealed with (finchecked, exit 73
# otherwise); writes streamed live, moves synced and wipes undone (rebuilt)
# seen. Then restarts every 3 finalizations (TL_D3_R3_EPOCH=3: over the
# pages, the finalized layers streamed), eviction under a 1 MiB budget, and
# kills early and late with a reopen (the WAL replayed with v2's roots) that
# passes a second workload; a given root off by a bit (TL_D3_R3_CANARY) must
# be caught.
RB=0
for s in $(seq 1 "$SEEDS"); do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  for R in 0 1 4; do
    cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
    rr=0
    TL_D3_R3=1 TL_D3_R3_W=$R "$W/s3" "$STEPS" "$s" 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" || rr=$?
    if [ "$rr" = 0 ]; then cmp_runs "r3 R=$R seed $s" "$W/f.out" "$W/r.out"; else bad "r3 R=$R seed $s: exit $rr: $(grep -m1 'state_disk3' "$W/r.out")"; fi
    fc=$(r3s "$W/r.out" finchecked); lv=$(r3s "$W/r.out" live); sy=$(r3s "$W/r.out" syncs)
    RB=$((RB + $(r3s "$W/r.out" rebuilt || echo 0)))
    if [ -n "$fc" ] && [ "$fc" -ge 1 ] && [ "$lv" -ge 1 ] && [ "$sy" -ge 1 ]; then ok "r3 R=$R seed $s: $fc finalizations from staging checked against their sealed roots, $lv live writes, $sy moves"
    else bad "r3 R=$R seed $s: counters finchecked=$fc live=$lv syncs=$sy"; fi
    k=$(kfin "$W/r.out")
    [ -n "$k" ] && [ "$k" -ge 40 ] && ok "r3 R=$R seed $s: $k of 48 pipelined blocks finalized from layers kept with r3's roots" || bad "r3 R=$R seed $s: kept-root finalizations $k"
  done
done
[ "$RB" -ge 1 ] && ok "r3: $RB accounts rebuilt after an undone wipe" || bad "r3: no undone wipe was rebuilt"
# r3's warm-up in the background (TL_D3_WARM_BG=1: the open posts it and does
# not wait, node/state_disk3_r3.tl d3s_warm): alike, and the open said so
"$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
for R in 1 4; do
  cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
  rr=0
  TL_D3_R3=1 TL_D3_R3_W=$R TL_D3_WARM_BG=1 "$W/s3" "$STEPS" 1 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" 2>&1 || rr=$?
  if [ "$rr" = 0 ] && grep -q '^state_disk3: r3 warm-up in the background' "$W/r.out" && ! grep -q '^state_disk3: r3 warm-up done ms' "$W/r.out"; then
    cmp_runs "r3 R=$R warm-up in the background ($(grep -c 'warm-up done (background)' "$W/r.out") done lines)" "$W/f.out" "$W/r.out"
  else bad "r3 R=$R warm-up in the background: exit $rr $(grep -m2 'warm-up' "$W/r.out" | tr '\n' ' ')"; fi
done
cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
"$W/sf" "$STEPS" 2 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
rr=0
env -u TL_D3_R3 "$W/s3" "$STEPS" 2 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" || rr=$?
if [ "$rr" = 0 ] && [ -n "$(r3s "$W/r.out" finchecked)" ]; then cmp_runs "r3 roots by default (no TL_D3_R3)" "$W/f.out" "$W/r.out"; else bad "default: exit $rr, or r3 did not run without TL_D3_R3"; fi
"$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
rr=0
TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_R3_EPOCH=3 "$W/s3" "$STEPS" 1 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" || rr=$?
rs=$(r3s "$W/r.out" restarts)
if [ "$rr" = 0 ] && [ -n "$rs" ] && [ "$rs" -ge 1 ]; then cmp_runs "r3 restarts ($rs)" "$W/f.out" "$W/r.out"; else bad "r3 restarts: exit $rr, restarts $rs"; fi
# merges every block (TL_D3_MERGE_K=1: each merge checks its block's given
# root) and every 32, with restarts every 3 finalizations (the layers above
# the pages streamed into r3 at each), every merge rebuilding its buckets and
# checking r3's bucket records against them (TL_V2_RECHECK=1, exit 119 on a
# difference); then the canaries: a restart that streams no layer
# (TL_D3_R3_PCAN=4) and a record's leaf count off by one (TL_D3_R3_PCAN=5)
# must be caught
BK=0
for K in 1 32; do
  for R in 1 4; do
    cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
    rr=0
    TL_D3_R3=1 TL_D3_R3_W=$R TL_D3_R3_EPOCH=3 TL_D3_MERGE_K=$K TL_V2_RECHECK=1 "$W/s3" "$STEPS" 1 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" || rr=$?
    BK=$((BK + $(r3s "$W/r.out" bkrec || echo 0)))
    rs=$(r3s "$W/r.out" restarts)
    if [ "$rr" = 0 ] && [ -n "$rs" ] && [ "$rs" -ge 1 ]; then cmp_runs "r3 merges every $K, R=$R, $rs restarts" "$W/f.out" "$W/r.out"; else bad "r3 merges every $K, R=$R: exit $rr, restarts $rs"; fi
  done
done
cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
rr=0
TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_R3_EPOCH=3 TL_D3_R3_PCAN=4 "$W/s3" "$STEPS" 1 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" 2>&1 || rr=$?
if [ "$rr" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/r.out") > /dev/null; then ok "r3 canary (a restart without the layers streamed) caught: exit $rr"
else bad "r3 canary (a restart without the layers streamed) not caught"; fi
[ "$BK" -ge 1 ] && ok "r3: $BK bucket records handed to v2's merges" || bad "r3: no bucket record handed"
caught=0
for s in 2 3 4; do
  [ "$caught" = 0 ] || break
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f5.out" || :
  cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
  rr=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_MERGE_K=1 TL_V2_RECHECK=1 TL_D3_R3_PCAN=5 "$W/s3" "$STEPS" "$s" 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" 2>&1 || rr=$?
  [ "$rr" != 0 ] && caught=$s
done
[ "$caught" != 0 ] && ok "r3 canary (a bucket record's count off by one) caught at seed $caught" || bad "r3 canary (a wrong bucket record) never caught"
cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
rr=0
TL_D3_R3=1 TL_D3_R3_W=4 TL_V3_RT_MIB=1 "$W/s3" "$STEPS" 1 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" || rr=$?
ne=$(grep -c '^state_disk3: evicted ' "$W/r.out" || :)
if [ "$rr" = 0 ] && [ "$ne" -ge 1 ]; then cmp_runs "r3 evict ($ne evictions)" "$W/f.out" "$W/r.out"; else bad "r3 evict: exit $rr, $ne evictions"; fi
# the 10th finalization from staging handed a root off by a bit
# (TL_D3_R3_CANARY=10): the store's root after that commit is not the head's
# (the driver's check), and a merge's root check (exit 116) or the next
# block's parent check would fail too
cp --sparse=always "$W/a.v2" "$W/r.v2"; rm -f "$W/r.v2.wal"
rr=0
TL_D3_R3=1 TL_D3_R3_W=1 TL_D3_R3_CANARY=10 "$W/s3" "$STEPS" 1 0 16 "$W/r.v2" 1 < "$W/g.lines" > "$W/r.out" 2>&1 || rr=$?
if [ "$rr" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/r.out") > /dev/null; then ok "r3 canary (a finalization's given root off by a bit) caught: exit $rr"
else bad "r3 canary (a wrong given root) not caught"; fi
for ms in 150 700; do
  cp --sparse=always "$W/a.v2" "$W/k.v2"; rm -f "$W/k.v2.wal"
  TL_D3_R3=1 TL_D3_R3_W=4 "$W/s3" "$STEPS" 1 0 16 "$W/k.v2" 1 < "$W/g.lines" > /dev/null 2>&1 & kp=$!
  sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
  rk=0
  TL_D3_R3=1 TL_D3_R3_W=4 "$W/s3" "$STEPS" 99 0 16 "$W/k.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
  g=$(sed -n 's/^G //p' "$W/k.out")
  if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$ROOT" ] || grep -q "^C [0-9]* $g\$" "$W/f.out" || grep -q "^R [Zz] [0-9]* $g " "$W/f.out"; }; then
    ok "r3: killed at $ms ms, reopened at a commit and passes"
  else bad "r3: killed at $ms ms, reopen exit $rk root $g: $(head -c 200 "$W/k.out" | tr '\n' ' ')"; fi
done
# the expiring-nonce ring and seen set (node/state_disk3_hot.tl): a store
# whose Nonce precompile holds a ring that came round (nonce_dump.py: 400
# hashes, their seen slots, the pointer at 0), the workload's
# check_and_mark in a quarter of the blocks (the driver's nonce argument),
# a 1 MiB budget so committed ring and seen entries leave the table and
# their misses come back from the tables (synced before every eviction):
# alike, every answer equal to the store's (TL_D3H_CHECK=1, exit 75 on a
# difference), and ring, seen and new-hash answers given (each mark's
# fresh hash's seen slot noted, as selection and the handler note theirs:
# node/handler.tl hd_seen_note, d3h_noted answers it absent). Canary: with
# TL_D3H_CHECK=2 every slot the tables do not name counts as noted (ring
# slots, the pointer answered zero), which the check must catch (exit 75).
fi
NS=$((STEPS * 10))
if part b || part c; then
cp "$W/d1.bin" "$W/d2.bin"
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d2.bin" 400 3
TL_V2_BUCKET=16 "$W/dt2" import "$W/h.v2" "$W/d2.bin" < "$W/g.lines" > /dev/null
fi
if part b; then
# the feeder (d3hf_*: ring and seen entries made resident between blocks,
# their hashes from the builder's process) off in seed 1, so the misses
# are answered, and on (the default) in seed 3 and with a 32 MiB budget in
# seed 5, where it must insert ring and seen entries; every inserted
# hash recomputed and value read from the store too (TL_D3H_CHECK=1)
for s in 1 3 5; do
  cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  rf=0; rh=0
  "$W/sf" "$NS" "$s" 0 16 "$W/d2.bin" 1 1 400 < "$W/g.lines" > "$W/f.out" || rf=$?
  # seed 3 with r3's roots (TL_D3_R3=1, 2 workers)
  r3=0; [ "$s" = 3 ] && r3=1
  fd=1; [ "$s" = 1 ] && fd=0
  mib=1; [ "$s" = 5 ] && mib=32
  # seed 5 evicts nothing, so nothing waits for the builder: its tables are
  # adopted at open (TL_D3H_WAIT=1), as a node past the build's seconds
  TL_D3H_WAIT=1 TL_D3H_FEED=$fd TL_D3_R3=$r3 TL_D3_R3_W=2 TL_V3_RT_MIB=$mib TL_D3H_CHECK=1 "$W/s3" "$NS" "$s" 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" || rh=$?
  nl=$(grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1)
  ar=$(echo "$nl" | sed -n 's/.* answers ring\/seen\/absent \([0-9]*\) \([0-9]*\) .*/\1/p')
  as=$(echo "$nl" | sed -n 's/.* answers ring\/seen\/absent \([0-9]*\) \([0-9]*\) .*/\2/p')
  fr=$(echo "$nl" | sed -n 's/.* fed ring\/seen\/refused\/bufs \([0-9]*\) \([0-9]*\) .*/\1/p')
  fs=$(echo "$nl" | sed -n 's/.* fed ring\/seen\/refused\/bufs \([0-9]*\) \([0-9]*\) .*/\2/p')
  an=$(echo "$nl" | sed -n 's/.* new \([0-9]*\).*/\1/p')
  if [ "$fd" = 0 ]; then want="${ar:-0} -ge 1 -a ${as:-0} -ge 1 -a ${fr:-1} -eq 0"; else want="${fr:-0} -ge 1 -a ${fs:-0} -ge 1"; fi
  want="$want -a ${an:-0} -ge 1"
  # shellcheck disable=SC2086
  if [ "$rf/$rh" = 0/0 ] && [ $want ]; then cmp_runs "nonce seed $s (feeder $fd, budget $mib MiB: ring $ar, seen $as answers, $fr, $fs fed, new-hash $an answers)" "$W/f.out" "$W/h.out"
  else bad "nonce seed $s: exit full=$rf disk3=$rh: $nl"; fi
done
# The tables' rebuild (node/state_disk3_hot.tl d3h_after_evict) pops v2's
# unfinalized (kept) layers only while v2 holds any (d3h_kpop: v2_unfin);
# under the stager it holds none, and the test builds halt (75) if it held
# one at a rebuild, or if one is left once popped (tests/d3_canary.tl
# d3t_h_kpop, d3t_h_kfin). Under the stager (TL_D3_STX=1, r3 roots): seeds 1
# and 3 (the feeder off and on) with a 1 MiB budget, so committed ring and
# seen entries leave the table at every idle while the random phase moves
# the position among pending blocks and drops sealed ones; seed 1 again
# with r3 restarted every few blocks (TL_D3_R3_XU=64, TL_D3X_SLOW=2: at
# least one restart); seed 3 with a lap counted at the 5th pointer move
# (TL_D3T_HLAP=5) and seed 1 over a ring of 256 with one at the 100th (the
# last phase, where pending blocks sit kept), so the tables are dropped and
# rebuilt under the stager: each alike with full mode, every answer the
# store's (TL_D3H_CHECK=1). Without the stager (v2's kept layers) the ring
# of 256's lap at the 100th move is rebuilt with a kept layer popped, alike;
# canary TL_D3T_KPOPCAN=1, that pop skipped: caught (75).
WA="1 1 400 0 0 0 64"
"$W/sf" 600 1 0 16 "$W/d2.bin" $WA < "$W/g.lines" > "$W/fw.out" || bad "nonce ring of 256: full run exit $?"
kp_one() { # tag seed "driver arguments" full.out env...
  local t=$1 s=$2 a=$3 fo=$4; shift 4
  cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  local ns=$NS; [ "$a" = "$WA" ] && ns=600
  rh=0
  # shellcheck disable=SC2086
  env TL_D3H_WAIT=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$@" "$W/s3" "$ns" "$s" 0 16 "$W/i.v2" $a < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
  ne=$(grep -c '^state_disk3: evicted ' "$W/h.out" || :)
  if [ "$rh" = 0 ] && [ "$ne" -ge 1 ]; then cmp_runs "nonce $t seed $s ($ne evictions)" "$fo" "$W/h.out"
  else bad "nonce $t seed $s: exit $rh, $ne evictions: $(grep -m1 'differs\|unfinalized' "$W/h.out" || :)"; fi
}
for s in 1 3; do
  "$W/sf" "$NS" "$s" 0 16 "$W/d2.bin" 1 1 400 < "$W/g.lines" > "$W/f$s.out" || bad "nonce seed $s: full run exit $?"
  fd=0; [ "$s" = 3 ] && fd=1
  kp_one "stager" "$s" "1 1 400" "$W/f$s.out" TL_D3_STX=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3H_FEED=$fd
done
kp_one "stager, r3 restarts" 1 "1 1 400" "$W/f1.out" TL_D3_STX=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_R3_XU=64 TL_D3X_SLOW=2
xr=$(stx "$W/h.out" xrest || :)
[ "${xr:-0}" -ge 1 ] && ok "nonce stager seed 1: $xr r3 restarts" || bad "nonce stager seed 1: no r3 restart (${xr:-none})"
kp_one "stager, a lap at the 5th move" 3 "1 1 400" "$W/f3.out" TL_D3_STX=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3T_HLAP=5
kp_one "stager, ring of 256, a lap at the 100th move" 1 "$WA" "$W/fw.out" TL_D3_STX=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3H_CAP0=256 TL_D3T_HLAP=100
kp_one "ring of 256, a lap at the 100th move, kept layers popped" 1 "$WA" "$W/fw.out" TL_D3H_CAP0=256 TL_D3T_HLAP=100
cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
# shellcheck disable=SC2086
TL_D3T_KPOPCAN=1 TL_D3H_CAP0=256 TL_D3T_HLAP=100 TL_D3H_WAIT=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" 600 1 0 16 "$W/i.v2" $WA < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 75 ] && grep -q '^state_disk3: a nonce rebuild over unfinalized v2 layers' "$W/h.out"; then ok "nonce rebuild canary (a needed pop of v2's kept layers skipped) caught: $(grep -m1 'unfinalized' "$W/h.out")"
else bad "nonce rebuild canary (a needed pop skipped) not caught: exit $rh"; fi
# A block that writes every index of the ring (a lap of marks in one
# block) is counted as a lap rather than modulo the ring (d3h_cap_chk):
# the same run over a ring of 64, whose end phase commits a block of 123
# marks: the line, and alike with every answer the store's.
cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
# shellcheck disable=SC2086
TL_D3H_CAP0=64 TL_D3H_WAIT=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" 600 1 0 16 "$W/i.v2" $WA < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 0 ] && grep -q '^state_disk3: a block wrote the whole nonce ring' "$W/h.out"; then cmp_runs "nonce: a block over the whole ring of 64 counted a lap ($(grep -m1 'whole nonce ring' "$W/h.out" | sed 's/.*ring: //'))" "$W/fw.out" "$W/h.out"
else bad "nonce: a block over the whole ring: exit $rh, $(grep -c 'whole nonce ring' "$W/h.out" || :) lines"; fi
# the feeder's canary (TL_D3H_FEED=9: every 7th ring index's hashed key off
# by a bit): the check mode stops at it (75)
cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_D3H_WAIT=1 TL_D3H_FEED=9 TL_V3_RT_MIB=32 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 75 ]; then ok "nonce feeder canary (a hashed key off by a bit) caught: exit 75"; else bad "nonce feeder canary not caught: exit $rh"; fi
cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_V3_RT_MIB=1 TL_D3H_CHECK=2 "$W/s3" "$NS" 1 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 75 ] && grep -q '^state_disk3: nonce answer differs' "$W/h.out"; then ok "nonce canary (every unnamed slot taken as noted) caught: $(grep -m1 '^state_disk3: nonce answer differs' "$W/h.out")"
else bad "nonce canary not caught: exit $rh"; fi
# the hashed-key hint (store/mpt.tl st_hk_hint: each fresh hash's seen slot
# with its keccak, as selection leaves a worker's; d3h_answer1 takes it,
# TL_D3H_CHECK=1 recomputing every one): its canary (TL_D3H_HKCAN=1, each
# taken key off by a bit) must be caught (exit 75)
cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_V3_RT_MIB=1 TL_D3H_FEED=0 TL_D3H_CHECK=1 TL_D3H_HKCAN=1 "$W/s3" "$NS" 1 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 75 ] && grep -q '^state_disk3: hinted key differs' "$W/h.out"; then ok "hint canary (a taken hashed key off by a bit) caught: exit 75"
else bad "hint canary not caught: exit $rh"; fi
# the clean-ring token (node/state_disk3_hot.tl d3h_tokchk: the builder
# checks, at its view, that every live slot of the precompile is a ring
# slot, the seen slot of a hash the ring holds or the pointer): the dump
# above holds that, so its tables hold the token ("token 1 0" on the nonce
# line); a dump that also holds a live seen entry no ring slot holds
# (nonce_dump.py's orphan) gets none ("token 0 1"), and with the run's first
# mark drawing that hash (the driver's argument 16) its seen read goes to
# the store: every answer the store's (TL_D3H_CHECK=1), the run alike with
# full mode. Canary: TL_D3H_TOKCAN=1 mints the token without the check, so
# the orphan's seen slot is answered absent: caught (exit 75).
cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_D3H_WAIT=1 TL_V3_RT_MIB=32 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 0 ] && grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1 | grep -q ' token 1 0'; then ok "nonce clean-ring token held on a clean ring"
else bad "nonce clean-ring token: exit $rh: $(grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1)"; fi
cp "$W/d1.bin" "$W/d3.bin"
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d3.bin" 400 3 1 0 1
rm -rf "$W/o.v2" "$W/o.v2.wal"
TL_V2_BUCKET=16 "$W/dt2" import "$W/o.v2" "$W/d3.bin" < "$W/g.lines" > /dev/null
OA="1 1 400 0 0 0 0 0 0 0 1"
rf=0; rh=0
"$W/sf" "$NS" 5 0 16 "$W/d3.bin" $OA < "$W/g.lines" > "$W/f.out" || rf=$?
cp --sparse=always "$W/o.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
TL_D3H_WAIT=1 TL_V3_RT_MIB=32 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" $OA < "$W/g.lines" > "$W/h.out" || rh=$?
nl=$(grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1)
if [ "$rf/$rh" = 0/0 ] && echo "$nl" | grep -q ' token 0 [1-9]'; then cmp_runs "nonce orphan seen entry: no token, its read from the store" "$W/f.out" "$W/h.out"
else bad "nonce orphan seen entry: exit full=$rf disk3=$rh: $nl"; fi
cp --sparse=always "$W/o.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_D3H_WAIT=1 TL_V3_RT_MIB=32 TL_D3H_CHECK=1 TL_D3H_TOKCAN=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" $OA < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 75 ] && grep -q '^state_disk3: nonce answer differs' "$W/h.out"; then ok "nonce token canary (minted without the check over an orphan seen entry) caught: $(grep -m1 '^state_disk3: nonce answer differs' "$W/h.out")"
else bad "nonce token canary not caught: exit $rh"; fi
# S_nonces (2D nonces: slot 0's mapping, a key family the tables never
# answer): a dump with a 2D nonce (nonce_dump.py's argument 2), the token
# held (TL_D3H_TOKCAN=1: the builder's check would refuse it over that
# slot) and every nonce op reading that 2D nonce (the driver's argument 16
# = 2): its read goes to the store, every answer the store's, alike with
# full. Canary: the same slot noted as a seen slot first (argument 16 = 3),
# so the tables answer it absent under the token: caught (75).
cp "$W/d1.bin" "$W/d4.bin"
python3 -I tests/node/state_disk3/nonce_dump.py "$W/d4.bin" 400 3 1 0 2
rm -rf "$W/n.v2" "$W/n.v2.wal"
TL_V2_BUCKET=16 "$W/dt2" import "$W/n.v2" "$W/d4.bin" < "$W/g.lines" > /dev/null
rf=0; rh=0
"$W/sf" "$NS" 5 0 16 "$W/d4.bin" 1 1 400 0 0 0 0 0 0 0 2 < "$W/g.lines" > "$W/f.out" || rf=$?
cp --sparse=always "$W/n.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
TL_D3H_TOKCAN=1 TL_D3H_WAIT=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" 1 1 400 0 0 0 0 0 0 0 2 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rf/$rh" = 0/0 ] && grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1 | grep -q ' token 1 '; then cmp_runs "nonce S_nonces key under the token: from the store" "$W/f.out" "$W/h.out"
else bad "nonce S_nonces key under the token: exit full=$rf disk3=$rh"; fi
cp --sparse=always "$W/n.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_D3H_TOKCAN=1 TL_D3H_WAIT=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" 1 1 400 0 0 0 0 0 0 0 3 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 75 ] && grep -q '^state_disk3: nonce answer differs' "$W/h.out"; then ok "nonce S_nonces canary (noted as a seen slot under the token) caught: $(grep -m1 '^state_disk3: nonce answer differs' "$W/h.out")"
else bad "nonce S_nonces canary not caught: exit $rh"; fi
# the genesis token alone (node/state_disk3_hot.tl d3h_gen_anchor; the
# test builds' TL_D3H_GCAN=1 takes the driver's unpinned genesis hash,
# argument 17): over the 2D-nonce dump the builder's check refuses ("token
# ... N > 0") and the genesis token holds it ("G 1"), every answer under it
# the store's and the run alike with full; anchored with a root that is not
# the state's (argument 17 = 2) no genesis token is minted ("G 0"); and the
# canary: over the orphan dump, the genesis token taken (GCAN, the state's
# root) answers the orphan's seen slot absent: caught (75).
rf=0; rh=0
"$W/sf" "$NS" 5 0 16 "$W/d4.bin" 1 1 400 0 0 0 0 0 0 0 2 1 < "$W/g.lines" > "$W/f.out" || rf=$?
cp --sparse=always "$W/n.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
TL_D3H_GCAN=1 TL_D3H_WAIT=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" 1 1 400 0 0 0 0 0 0 0 2 1 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
nl=$(grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1)
if [ "$rf/$rh" = 0/0 ] && echo "$nl" | grep -q ' token 1 [1-9][0-9]* 1'; then cmp_runs "nonce genesis token alone (the builder refused over a 2D nonce)" "$W/f.out" "$W/h.out"
else bad "nonce genesis token alone: exit full=$rf disk3=$rh: $nl"; fi
cp --sparse=always "$W/n.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_D3H_GCAN=1 TL_D3H_WAIT=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" 1 1 400 0 0 0 0 0 0 0 2 2 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
nl=$(grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1)
if [ "$rh" = 0 ] && echo "$nl" | grep -q ' token 0 [1-9][0-9]* 0'; then ok "nonce genesis token refused when block 0's root is not the state's"
else bad "nonce genesis token with a wrong root: exit $rh: $nl"; fi
cp --sparse=always "$W/o.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_D3H_GCAN=1 TL_D3H_WAIT=1 TL_V3_RT_MIB=32 TL_D3H_CHECK=1 "$W/s3" "$NS" 5 0 16 "$W/i.v2" $OA 1 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 75 ] && grep -q '^state_disk3: nonce answer differs' "$W/h.out"; then ok "nonce genesis token canary (TL_D3H_GCAN over an orphan seen entry) caught: $(grep -m1 '^state_disk3: nonce answer differs' "$W/h.out")"
else bad "nonce genesis token canary not caught: exit $rh"; fi
# the genesis token's pins (node/state_disk3_hot.tl D3H_GCLEAN): each
# pinned chain's genesis file holds no storage under the precompile
if python3 -I tests/node/state_disk3/gclean.py; then ok "genesis token pins: no nonce-precompile storage in their genesis"; else bad "genesis token pins"; fi
# the token minted while blocks run (seed 1, a 1 MiB budget, no
# TL_D3H_WAIT: the builder checks while the workload commits; its view held
# across the check's two scans)
cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
rh=0
TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" 1 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
if [ "$rh" = 0 ] && grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1 | grep -q ' token 1 0'; then ok "nonce clean-ring token minted while blocks run"
else bad "nonce clean-ring token while blocks run: exit $rh: $(grep '^state_disk3: nonce ring ' "$W/h.out" | tail -n 1)"; fi
# and with destroys of the precompile among the workload's (no chain makes
# one): a committed one drops the tables (off 12), alike before and after
destroy_runs 2 4
# the split mempool process's seen answers (node/state_disk3_rds.tl): a
# forked reader (TL_SPLITVAL=1 with TL_D3RS_T=1: src-tl/tests/d3rs_front.tl,
# st_fork_rd 3 as the mempool process) reads ring slots, the seen slots of
# the hashes they hold and fresh hashes' seen slots, each noted, at views
# it opens while this process runs the nonce workload (commits, a sync
# before every eviction, evictions under the 1 MiB budget, the builder's
# tables adopted meanwhile in seed 1 and before the first block in seed 5):
# alike, and with TL_D3H_CHECK=1 (seed 1; TL_D3R_SEEN=2 as well in seed 5)
# every answer the seen set gave compared with the store at the same view
# (exit 75 on a difference, which this test reads from the output: the
# reader is a child), answers given; the first view (pinned at the first
# block) held until a hash marked after it has left the record table,
# whose seen slot must then read 0 at that view (the oracle, reached in
# every run: the view re-pinned, as the epoch bound makes it), and every
# later 8th view at most about 2 s for the same. Canaries: the
# generation and held words ignored (TL_D3H_CHECK=2, the owner's canary
# knob, or TL_D3R_SEEN=3: answers from the builder's half-built tables,
# before the owner holds them and its own canary can fire) caught by the
# reader's store check; the epoch bound
# ignored (TL_D3R_SEEN=4: a value synced after the view) caught by the
# oracle, in seed 1 and in seed 3.
rds_wait() { local t=0; while pgrep -f "$W/i.v2" > /dev/null && [ $t -lt 100 ]; do sleep 0.1; t=$((t + 1)); done; }
rds_run() { # seed TL_D3R_SEEN extra-env
  cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  rh=0
  # shellcheck disable=SC2086
  env TL_SPLITVAL=1 TL_D3RS_T=1 TL_D3R_SEEN=$2 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 $3 "$W/s3" "$NS" "$1" 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
  rds_wait
}
for s in 1 5; do
  rf=0
  "$W/sf" "$NS" "$s" 0 16 "$W/d2.bin" 1 1 400 < "$W/g.lines" > "$W/f.out" || rf=$?
  m=1; ex=""; [ "$s" = 5 ] && { m=2; ex=TL_D3H_WAIT=1; }
  rds_run "$s" "$m" "$ex"
  l=$(grep '^state_disk3: rd seen answered ' "$W/h.out" | tail -n 1)
  # "... answered A named N fell back gen/epoch/unheld/untok G E U T checked/unchecked C K"
  # (T: not named and no clean-ring token, node/state_disk3_hot.tl d3h_tok)
  v=$(echo "$l" | sed -n 's/.* answered \([0-9]*\) named \([0-9]*\) fell back gen\/epoch\/unheld\/untok \([0-9]*\) \([0-9]*\) \([0-9]*\) \([0-9]*\) checked\/unchecked \([0-9]*\) \([0-9]*\)/\1 \2 \3 \4 \5 \7 \8 \6/p')
  set -- ${v:-x x x x x x x x}
  o=$(grep '^state_disk3: rd seen oracle checked' "$W/h.out" | tail -n 1)
  # the oracle reached: "... checked <c> repinned <r> older <naps>", c + r > 0
  orc=$(echo "$o" | sed -n 's/.* checked \([0-9]*\) repinned \([0-9]*\) .*/\1 + \2/p')
  orc=$((${orc:-0}))
  if [ "$rf/$rh" != 0/0 ] || [ "$1" = x ] || grep -q 'differs' "$W/h.out" || [ "$6" -lt 1 ] || [ -z "$o" ] || [ "$orc" -lt 1 ]; then
    bad "split seen answers seed $s: exit full=$rf disk3=$rh: [$l] [$o] $(grep -m1 differs "$W/h.out" || :)"
  else cmp_runs "split seen answers seed $s ($1 answered, $2 named, $6 equal to the store, $7 not compared; fell back: $3 generation, $4 re-pinned, $5 not held, $8 no token; ${o#state_disk3: rd seen })" "$W/f.out" "$W/h.out"; fi
done
rds_run 1 1 TL_D3H_CHECK=2
if grep -q '^state_disk3: rd seen answer differs' "$W/h.out"; then ok "split seen canary (TL_D3H_CHECK=2: generation and held ignored) caught: $(grep -m1 '^state_disk3: rd seen answer differs' "$W/h.out")"
else bad "split seen canary (TL_D3H_CHECK=2: generation and held ignored) not caught: exit $rh $(grep -m1 'nonce answer differs' "$W/h.out" || :)"; fi
caught=""; missed=""
for s in 1 3; do
  rds_run "$s" 4 ""
  if grep -q '^state_disk3: rd seen oracle differs' "$W/h.out"; then caught="$caught $s: $(grep -m1 '^state_disk3: rd seen oracle differs' "$W/h.out")"; else missed="$missed $s"; fi
done
[ -z "$missed" ] && ok "split seen canary (epoch bound ignored) caught in seed$caught" || bad "split seen canary (epoch bound ignored) not caught in seed$missed"
# the reader without the clean-ring token (node/state_disk3_rds.tl d3rs_try):
# over the orphan dump (part b's token cases above) the split mempool
# process reads every seen slot the table does not name from the store
# (untok > 0), every answer the store's, the run alike
if [ -f "$W/o.v2" ]; then
  rf=0
  "$W/sf" "$NS" 1 0 16 "$W/d3.bin" 1 1 400 < "$W/g.lines" > "$W/f.out" || rf=$?
  cp --sparse=always "$W/o.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  rh=0
  TL_SPLITVAL=1 TL_D3RS_T=1 TL_D3R_SEEN=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 TL_D3H_WAIT=1 "$W/s3" "$NS" 1 0 16 "$W/i.v2" 1 1 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
  rds_wait
  l=$(grep '^state_disk3: rd seen answered ' "$W/h.out" | tail -n 1)
  ut=$(echo "$l" | sed -n 's/.* gen\/epoch\/unheld\/untok [0-9]* [0-9]* [0-9]* \([0-9]*\) .*/\1/p')
  if [ "$rf/$rh" = 0/0 ] && [ "${ut:-0}" -ge 1 ] && ! grep -q 'differs' "$W/h.out"; then cmp_runs "split seen answers with no token ($ut read from the store)" "$W/f.out" "$W/h.out"
  else bad "split seen answers with no token: exit full=$rf disk3=$rh: [$l]"; fi
fi
# the stager (TL_D3_STX=1 with r3's forked workers, node/state_disk3_stx.tl):
# a forked process owns the store and stages and finalizes every committed
# block the validator hands it; the validator reads the store at a view that
# lags the table (the table evicts nothing newer). At 1 and 4 workers every
# G, E, R and C line alike, the store's root after every commit the head's
# (the driver's check, once the stager took every block), most blocks handed
# from their keep and at least 40 of the 48 pipelined ones; inline r3 runs
# no stager. Merges every block and every 32 with every merge checking r3's
# records, a 1 MiB budget, the split mempool process reading through it
# (it waits for the stager's epoch; with TL_D3R_LAG=1 it reads misses from
# a view behind the table instead, the 1 MiB budget evicting under it), the
# pipelined phase, the nonce
# workload with destroys, kills and reopens: alike or at a commit. Canaries:
# a given root off by a bit (TL_D3_R3_CANARY=10), a record's leaf count
# off by one (TL_D3_R3_PCAN=5, exit 119 from the stager's merge), the
# attach's keep staged with the open block shown (TL_D3P_CANARY=1) and the
# ring's pages given back past the entries taken (TL_D3X_PCAN=1) caught.
# Merging every block, some views move on at a block's begin (padv), ahead
# of its reads.
# The ring resident at its smallest (TL_D3X_RING=64 MiB, the default 512:
# node/state_disk3_stx.tl), wrapping many times: alike. Off (TL_D3X_RING=0),
# the ring's taken pages given back (TL_D3X_PUNCH=1: at every pass between
# blocks) with 4 workers, merges every block, the split mempool process and
# a 1 MiB budget: alike, some pages given back.
# The seal that never waits for the ring (TL_D3X_SEALNB=1, the stager held
# 200 ms every 16 entries, TL_D3X_STALL; =2 also refuses every third keep at
# its seal, so those commits root again and hand their entries from
# staging, with merges every block): alike, some keeps refused with =2.
for s in $(seq 1 "$SEEDS"); do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  for R in 1 4; do
    cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
    rx=0
    TL_D3_R3=1 TL_D3_R3_W=$R TL_D3_STX=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
    k=$(kfin "$W/x.out"); kp=$(stx "$W/x.out" kpub); tk=$(stx "$W/x.out" taken)
    if [ "$rx" = 0 ] && [ -n "$tk" ] && [ "$tk" -ge 1 ] && [ -n "$k" ] && [ "$k" -ge 40 ] && [ "${kp:-0}" -ge 20 ]; then
      cmp_runs "stager R=$R seed $s ($tk blocks taken, $kp from a keep, $k of 48 pipelined)" "$W/f.out" "$W/x.out"
    else bad "stager R=$R seed $s: exit $rx K $k $(grep '^stx ' "$W/x.out" | tail -1) $(grep -m1 'state_disk3' "$W/x.out")"; fi
  done
done
"$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
rx=0
TL_D3_R3=1 TL_D3_R3_W=0 TL_D3_STX=1 "$W/s3" "$STEPS" 1 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
if [ "$rx" = 0 ] && ! grep -q '^stx ' "$W/x.out"; then cmp_runs "stager: inline r3 runs none" "$W/f.out" "$W/x.out"; else bad "stager inline: exit $rx $(grep '^stx ' "$W/x.out")"; fi
for e in "TL_D3_MERGE_K=1 TL_V2_RECHECK=1" "TL_D3_MERGE_K=32 TL_V2_RECHECK=1 TL_D3_R3_W=4" "TL_V3_RT_MIB=1" "TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_V3_PF_BLK=1" "TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_V3_PF_BLK=0 TL_V3_RT_MIB=1" "TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_V3_PF_BLK=1 TL_D3R_LAG=1" "TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_V3_PF_BLK=0 TL_V3_RT_MIB=1 TL_D3R_LAG=1" "TL_D3X_RING=0 TL_D3X_PUNCH=1 TL_D3_R3_W=4" "TL_D3X_RING=0 TL_D3X_PUNCH=1 TL_D3_MERGE_K=1 TL_V2_RECHECK=1 TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_D3R_LAG=1 TL_V3_RT_MIB=1" "TL_D3X_RING=64 TL_D3_R3_W=4" "TL_D3X_RING=64 TL_D3_MERGE_K=1 TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_D3R_LAG=1" "TL_D3X_SEALNB=1 TL_D3X_RING=64 TL_D3X_STALL=200" "TL_D3X_SEALNB=2 TL_D3X_RING=64 TL_D3_MERGE_K=1 TL_V2_RECHECK=1"; do
  for s in 1 2; do
    "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
    cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
    rx=0
    # shellcheck disable=SC2086
    env TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 $e "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
    case "$e" in *PUNCH*) [ "$(stx "$W/x.out" punched)" -gt 0 ] 2> /dev/null || rx="$rx (no ring page given back)";; esac
    # merges every block: the view follows adoptions at a block's begin
    # (state_disk3_stx.tl d3x_pre), not only at a read
    case "$e" in TL_D3_MERGE_K=1*) [ "$(stx "$W/x.out" padv)" -gt 0 ] 2> /dev/null || rx="$rx (no view moved ahead of a block)";; esac
    # TL_D3X_SEALNB=2 refuses every third keep at its seal: those blocks
    # root again and hand their entries at the commit (d3s_fin), alike
    case "$e" in TL_D3X_SEALNB=2*) [ "$(stx "$W/x.out" snbref)" -gt 0 ] 2> /dev/null && [ "$(stx "$W/x.out" fpub)" -gt 0 ] 2> /dev/null || rx="$rx (no keep refused at a seal, or none handed at its commit)";; esac
    if [ "$rx" = 0 ] && [ -n "$(stx "$W/x.out" taken)" ]; then cmp_runs "stager $e seed $s ($(stx "$W/x.out" taken) taken, $(stx "$W/x.out" advances) views, $(stx "$W/x.out" padv) ahead of a block, $(stx "$W/x.out" radv) at a read)" "$W/f.out" "$W/x.out"
    else bad "stager $e seed $s: exit $rx $(grep -m1 'state_disk3' "$W/x.out")"; fi
  done
done
# the merge's pages read ahead (TL_D3X_WARM, node/state_disk3_stx.tl d3xw_*)
# with merges every block: in index order, paced by the merge's own reads (1,
# the default), every page at once in layer order (2), none (0). Alike, every
# run with a warmer has one that read pages, and none prints with 0.
for wm in 1 2 0; do
  "$W/sf" "$STEPS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3_MERGE_K=1 TL_D3X_WARM=$wm "$W/s3" "$STEPS" 1 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  nw=$(grep -c '^state_disk3: merge read-ahead pages [1-9]' "$W/x.out" || :)
  na=$(grep -c '^state_disk3: merge read-ahead pages' "$W/x.out" || :)
  if [ "$wm" = 0 ]; then [ "${na:-0}" = 0 ] || rx="$rx ($na warmers with TL_D3X_WARM=0)"
  else [ "${nw:-0}" -ge 1 ] || rx="$rx (no warmer read a page)"; fi
  if [ "$rx" = 0 ]; then cmp_runs "stager TL_D3X_WARM=$wm ($na warmers, $nw read pages)" "$W/f.out" "$W/x.out"
  else bad "stager TL_D3X_WARM=$wm: exit $rx $(grep -m1 'state_disk3' "$W/x.out")"; fi
done
fi
if part c; then
sx_runs
xrest_runs
rva_runs
evict_runs
# workers that live long after a restart (a budget of 1,500 units: a restart
# every ~40 closes) over 4x the steps at 4 workers: alike, at least two
# restarts. Canary TL_D3S_XCAN=3 (r3's own region read-only in the workers
# the stager forks): they die, and the error line names their signal.
LS=$((STEPS * 4))
"$W/sf" "$LS" 1 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
rx=0
TL_D3_R3=1 TL_D3_R3_W=4 TL_D3_STX=1 TL_D3_R3_XU=1500 TL_D3X_SLOW=1 "$W/s3" "$LS" 1 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
xr=$(stx "$W/x.out" xrest || :)
if [ "$rx" = 0 ] && [ "${xr:-0}" -ge 2 ]; then cmp_runs "stager restart, long-lived workers ($LS steps, $xr restarts)" "$W/f.out" "$W/x.out"
else bad "stager restart, long-lived workers: exit $rx restarts ${xr:-none} $(grep -m1 'r3 failed' "$W/x.out" || :)"; fi
cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
rx=0
TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3_R3_XU=64 TL_D3S_XCAN=3 "$W/s3" "$STEPS" 1 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
if [ "$rx" = 74 ] && grep -q 'r3 failed, error 8 .* dead [1-9][0-9]* pid [0-9]* signal 11' "$W/x.out"; then ok "stager restart canary 3: the dead workers' signal named"
else bad "stager restart canary 3: exit $rx $(grep -m1 'r3 failed' "$W/x.out" || :)"; fi
# the block-begin prefetch alone with the stager (TL_V3_PF=4: admission's
# prefetch off, no side table; node/state_disk3_pfb.tl d3pf_run): the
# validator reads v2 at its view, so each batch begins as its misses do and
# a batch that met a page freed under the view runs again whole. Alike
# with full mode as is, with merges every block, the 1 MiB budget and the
# split mempool process (no side table, no admission batches), filling
# entries; with every batch's first try meeting a freed page (TL_V3_PF=10)
# every batch runs again, alike; with every try (11) every batch is
# dropped and nothing filled, alike.
pfn() { pfline "$1" | sed -n "s/.* $2 \([0-9]*\)\/\([0-9]*\).*/\1 \2/p"; }
for e in "TL_V3_PF=4" "TL_V3_PF=4 TL_D3_MERGE_K=1 TL_V2_RECHECK=1" "TL_V3_PF=4 TL_V3_RT_MIB=1" "TL_V3_PF=4 TL_SPLITVAL=1 TL_V3_PF_SPLIT=1" "TL_V3_PF=10 TL_D3_MERGE_K=1" "TL_V3_PF=11"; do
  for s in 1 2; do
    "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
    cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
    rx=0
    # shellcheck disable=SC2086
    env TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 $e "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
    t="stager $e seed $s"
    pff=$(pfn "$W/x.out" "filled a\/s" || :); pfa=$(pfn "$W/x.out" "again\/drop" || :)
    # shellcheck disable=SC2086
    set -- ${pff:-x x} ${pfa:-x x}
    case "$e" in
      *=11*) want=$([ "$1/$2" = 0/0 ] && [ "$4" != x ] && [ "$4" -ge 1 ] && echo y || :) ;;
      *=10*) want=$([ "$1" != x ] && [ "$3" != x ] && [ $(($1 + $2)) -gt 0 ] && [ "$3" -ge 1 ] && [ "$4" = 0 ] && echo y || :) ;;
      *) want=$([ "$1" != x ] && [ "$4" = 0 ] && [ $(($1 + $2)) -gt 0 ] && echo y || :) ;;
    esac
    if [ "$rx" = 0 ] && [ -n "$(stx "$W/x.out" taken)" ] && [ -n "$want" ] && ! grep -q ' side a/s \|^state_disk3: adm pf txs ' "$W/x.out"; then
      cmp_runs "$t (filled a/s $1/$2, again/drop $3/$4)" "$W/f.out" "$W/x.out"
    else bad "$t: exit $rx [$(pfline "$W/x.out")] $(grep -m1 'state_disk3: [^p]' "$W/x.out")"; fi
  done
done
# admission's reads ahead into the mempool process's epoch cache
# (node/state_disk3_rd.tl d3r_batch_fill; TL_V3_PF_ADM, node/state_disk3_pfb.tl):
# with the side table (ADM=1) and without it (2: the child's batches feed
# its own cache alone), every answer the cache gives read from the store too
# at the same epoch (TL_D3R_CCHK=1, exit 75 on a difference), with the
# lagging view and a 1 MiB budget: alike, and the child's batches put keys
# into its cache (ahead > 0); without the side table the validator takes
# nothing from one (no "side a/s" on its line). The canary
# (TL_D3R_CCHK=2: every slot put with its low bit flipped) is caught (75).
for e in "TL_V3_PF_ADM=1 TL_V3_PF_BLK=1" "TL_V3_PF_ADM=2 TL_V3_PF_BLK=1 TL_V3_RT_MIB=1" "TL_V3_PF_ADM=2 TL_V3_PF_BLK=0"; do
  for s in 1 2; do
    "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
    cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
    rx=0
    # shellcheck disable=SC2086
    env TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_D3R_LAG=1 TL_D3R_CCHK=1 $e "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
    sleep 0.2
    ah=$(grep '^d3r reads=' "$W/x.out" | tail -1 | sed -n 's/.* ahead=\([0-9]*\).*/\1/p')
    l=$(pfline "$W/x.out")
    fl=$(echo "$l" | sed -n 's/.* filled a\/s \([0-9]*\)\/\([0-9]*\) .*/\1 \2/p')
    t="ahead $e seed $s"
    case $e in
    *ADM=2*) okc=$([ "${ah:-0}" -gt 0 ] && ! echo "$l" | grep -q ' side a/s ' && echo 1 || echo 0) ;;
    *) okc=$([ "${ah:-0}" -gt 0 ] && echo "$l" | grep -q ' side a/s ' && echo 1 || echo 0) ;;
    esac
    if [ "$rx" != 0 ]; then bad "$t: exit $rx $(grep -m1 'state_disk3' "$W/x.out")"
    elif [ "$okc" != 1 ]; then bad "$t: ahead ${ah:-none}, filled [$fl], line [$l]"
    else cmp_runs "$t (ahead $ah, block-begin filled a/s ${fl:-none})" "$W/f.out" "$W/x.out"; fi
  done
done
caught=0
for s in 1 2 3; do
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_SPLITVAL=1 TL_V3_PF_SPLIT=1 TL_V3_PF=2 TL_V3_PF_ADM=2 TL_D3R_LAG=1 TL_D3R_CCHK=2 "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  sleep 0.2
  [ "$rx" = 75 ] && grep -q '^state_disk3: rd cache answer differs' "$W/x.out" && caught=$((caught + 1))
done
[ "$caught" -ge 1 ] && ok "ahead canary (cached slots off by a bit) caught in $caught of 3 seeds" || bad "ahead canary not caught"
caught=0
for s in 1 2 3; do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3_R3_CANARY=10 "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  if [ "$rx" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then caught=$((caught + 1)); fi
done
[ "$caught" -ge 1 ] && ok "stager: a given root off by a bit caught in $caught of 3 seeds" || bad "stager: the root canary not caught"
# the ring's pages given back up to the head (TL_D3X_PCAN=1: entries not
# taken yet punched too) must be caught: the stager reads zeros (95) or
# finalizes other writes
caught=0
for s in 1 2; do
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3X_RING=0 TL_D3X_PUNCH=1 TL_D3X_PCAN=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  if [ "$rx" != 0 ] || ! diff <(grep '^[GERC] ' "$W/f.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then caught=$((caught + 1)); fi
done
[ "$caught" = 2 ] && ok "stager: the ring given back past the entries taken caught in 2 of 2 seeds" || bad "stager: the ring canary caught in $caught of 2 seeds"
caught=0
for s in 2 3 4; do
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3_MERGE_K=1 TL_V2_RECHECK=1 TL_D3_R3_PCAN=5 "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  [ "$rx" = 119 ] && caught=$((caught + 1))
done
[ "$caught" -ge 1 ] && ok "stager: a record off by one caught (exit 119) in $caught of 3 seeds" || bad "stager: the record canary not caught"
for s in 1 2; do
  # shellcheck disable=SC2086
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" $PA < "$W/g.lines" > "$W/pf.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0
  # shellcheck disable=SC2086
  TL_PIPE=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" $PA < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  read -r _ pdef _ patt pkept _ _ _ <<< "$(grep '^P ' "$W/x.out" | head -1)"
  if [ "$rx" = 0 ] && [ "${pdef:-0}" -ge 25 ] && [ "${patt:-0}" -ge 20 ] && [ "${pkept:-0}" -ge 20 ]; then cmp_runs "stager pipelined seed $s ($pdef deferred, $pkept kept at the attach)" "$W/pf.out" "$W/x.out"
  else bad "stager pipelined seed $s: exit $rx $(grep '^P ' "$W/x.out" | head -1)"; fi
done
caught=0
for s in 1 2 3; do
  # shellcheck disable=SC2086
  "$W/sf" "$STEPS" "$s" 0 16 "$W/d1.bin" $PA < "$W/g.lines" > "$W/pf.out" || :
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  rx=0; ro=0
  # shellcheck disable=SC2086
  TL_PIPE=1 TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_D3P_CANARY=1 "$W/s3" "$STEPS" "$s" 0 16 "$W/x.v2" $PA < "$W/g.lines" > "$W/x.out" 2>&1 || rx=$?
  "$W/s3" "$STEPS" 99 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/xo.out" 2>&1 || ro=$?
  if [ "$rx/$ro" != 0/0 ] || ! diff <(grep '^[GERC] ' "$W/pf.out") <(grep '^[GERC] ' "$W/x.out") > /dev/null; then caught=$((caught + 1)); fi
done
[ "$caught" -ge 1 ] && ok "stager: the attach's keep with the open block shown caught in $caught of 3 seeds" || bad "stager: the attach canary not caught"
"$W/sf" "$STEPS" 2 0 16 "$W/d1.bin" 1 < "$W/g.lines" > "$W/f.out" || :
for ms in 150 450 900; do
  cp --sparse=always "$W/a.v2" "$W/x.v2"; rm -f "$W/x.v2.wal"
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 "$W/s3" "$STEPS" 2 0 16 "$W/x.v2" 1 < "$W/g.lines" > /dev/null 2>&1 & kp=$!
  sleep "0.$(printf '%03d' "$ms")"; kill -9 "$kp" 2>/dev/null || :; wait "$kp" 2>/dev/null || :
  rk=0
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 "$W/s3" "$STEPS" 99 0 16 "$W/x.v2" 1 < "$W/g.lines" > "$W/k.out" 2>&1 || rk=$?
  g=$(sed -n 's/^G //p' "$W/k.out")
  if [ "$rk" = 0 ] && [ -n "$g" ] && { [ "$g" = "$ROOT" ] || grep -q "^C [0-9]* $g\$" "$W/f.out" || grep -q "^R [Zz] [0-9]* $g " "$W/f.out"; }; then
    ok "stager: killed at $ms ms, reopened at a commit and passes"
  else bad "stager: killed at $ms ms, reopen exit $rk root $g: $(head -c 200 "$W/k.out" | tr '\n' ' ')"; fi
done
for sm in "3 1" "2 2"; do
  read -r s m <<< "$sm"
  cp --sparse=always "$W/h.v2" "$W/i.v2"; rm -f "$W/i.v2.wal"
  rf=0; rh=0
  "$W/sf" "$NS" "$s" 0 16 "$W/d2.bin" 1 "$m" 400 < "$W/g.lines" > "$W/f.out" || rf=$?
  TL_D3_R3=1 TL_D3_R3_W=2 TL_D3_STX=1 TL_V3_RT_MIB=1 TL_D3H_CHECK=1 "$W/s3" "$NS" "$s" 0 16 "$W/i.v2" 1 "$m" 400 < "$W/g.lines" > "$W/h.out" 2>&1 || rh=$?
  if [ "$rf/$rh" = 0/0 ] && [ -n "$(stx "$W/h.out" taken)" ]; then cmp_runs "stager nonce seed $s mode $m" "$W/f.out" "$W/h.out"
  else bad "stager nonce seed $s mode $m: exit full=$rf disk3=$rh: $(grep -m1 'state_disk3' "$W/h.out")"; fi
done
# the owner run (TL_V2_NRUN): see nrun_runs
nrun_runs
# the Nonce precompile's own database (TL_D3_NDB): see ndb_runs
ndb_runs
# counters and ring offsets driven past their wrap with small sizes
# (tests/node/state_disk3/wrap.sh: the nonce tables over a pre-T11 ring,
# r3's kept records ring, the forked reader's code area, the stager's
# write end), over this run's binaries
if SF="$W/sf" S3="$W/s3" DT2="$W/dt2" bash tests/node/state_disk3/wrap.sh > "$W/wrap.out" 2>&1; then ok "wrap: $(tail -n 1 "$W/wrap.out")"
else bad "wrap: $(grep '^FAIL' "$W/wrap.out" | head -n 3 | tr '
' ' ') $(tail -n 1 "$W/wrap.out")"; fi
fi
if [ -z "${PART:-}" ]; then
  kid_runs
  feed_runs
  chunk_runs
  par_runs
  pwsel_runs
fi
echo "state_disk3: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

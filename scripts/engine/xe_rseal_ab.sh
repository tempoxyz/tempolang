#!/bin/bash
# xe_rseal_ab.sh: the bench box A/B of TL_XE_RSEAL=1 (docs/engine/xe_pipe_roots.md
# step 1: the sealer's transactions root and list are the seal's) against
# TL_XE=4 alone, on one bundle. Run from a checkout's root on an m4-metal-large
# box prepared by xe_box.sh setup; needs xe_box.sh from 943cb1d4 or later
# (clock gate, env and memory per row, verify with the other root engine).
#   STATE_FILES=xe FULL_R3=1 bash scripts/engine/xe_rseal_ab.sh pack [BUNDLE]
#   sudo -E bash scripts/engine/xe_rseal_ab.sh run [BUNDLE] [PREFIX]
#   bash scripts/engine/xe_rseal_ab.sh show [PREFIX] [BUNDLE]   (SYMS: the bundle's symbols)
# run: the clock gate, then w1 (a warm-up with the toggle on, dropped) and
# b1 t1 b2 t2 b3 t3 interleaved (b: TL_XE=4, t: TL_XE=4 TL_XE_RSEAL=1), the
# gate again after; every row verified (xe_box.sh run's VERIFY=1: Rust's
# replay and a STATE_FILES=full validator rooting with the other engine) and
# refused by show below GATE_MIN (3900 MHz). show: xe_box.sh show of the rows,
# then each row's leader split from its node log's XP lines (x4_txr_us,
# x4_blk_us, seal_us and the wait for the sealer per landed transaction),
# L's CPU (loadprof/breakdown.py serial_us_tx) and L's on-CPU / r3 roots
# wait / idle split from psamp's serial-thread samples (serial_states), N=3
# an arm. The roots wait is what deferring the root (xe_pipe_roots.md
# step 3) removes; step 1 should leave it unchanged.
set -eu
cmd=${1:-}; shift || true
SD=${SD:-/data/storage}
B=${1:-$SD/bundle-xe-rseal}
P=${2:-rs}
ENV="TL_XE=4 TL_XE_SRC=1 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000"
case $cmd in
  pack)
    STATE_FILES=xe FULL_R3=1 bash scripts/engine/xe_box.sh pack "$B" ;;
  run)
    bash scripts/engine/xe_box.sh gate | tee "$SD/results/$P.gate0" || true
    for arm in w1 b1 t1 b2 t2 b3 t3; do
      case $arm in t*|w*) e="$ENV TL_XE_RSEAL=1" ;; *) e="$ENV" ;; esac
      # shellcheck disable=SC2086
      bash scripts/engine/xe_box.sh run "$P-$arm" "$B" $e
    done
    bash scripts/engine/xe_box.sh gate | tee "$SD/results/$P.gate1" || true ;;
  show)
    P=${1:-rs}
    B=${2:-$SD/bundle-xe-rseal}
    bash scripts/engine/xe_box.sh show $(for a in b1 t1 b2 t2 b3 t3; do printf '%s ' "$P-$a"; done)
    for a in b1 t1 b2 t2 b3 t3; do
      log=$(cat "$SD/results/$P-$a.logname" 2>/dev/null || true)
      [ -n "$log" ] && [ -f "$log" ] || { echo "$P-$a: no node log"; continue; }
      # XP lines of busy blocks (n >= 5000): the seal's split per transaction
      grep '^XP ' "$log" | tr ' ' '\n' | awk -v tag="$P-$a" '
        /^n=/ { if (n >= 5000) { N += n; S += seal; T += txr; K += blk; W += zw; R += root } n = substr($0, 3) + 0; seal = txr = blk = zw = root = 0; next }
        /^seal_us=/ { seal = substr($0, 9) + 0 } /^x4_txr_us=/ { txr = substr($0, 11) + 0 }
        /^x4_blk_us=/ { blk = substr($0, 11) + 0 } /^x4_wait_us=/ { zw = substr($0, 12) + 0 }
        /^exe_us=/ { root = substr($0, 8) + 0 }
        END { if (n >= 5000) { N += n; S += seal; T += txr; K += blk; W += zw; R += root }
              if (N > 0) printf "%s busy_tx=%d seal=%.3f txr=%.3f blk=%.3f zwait=%.3f exe=%.3f us/tx\n", tag, N, S / N, T / N, K / N, W / N, R / N }'
      syms=${SYMS:-$(ls "$B"/*.syms 2>/dev/null | head -1)}
      # L's split as the leader profiles take it: on-CPU (serial_busy, state R),
      # the wait for r3's roots (the futex states whose blocked syscall returns
      # into r3's waits) and idle (poll, nanosleep), from psamp's 10 ms samples
      python3 scripts/engine/loadprof/breakdown.py "$SD/results" "$P-$a" "$log" "$syms" 2>/dev/null | python3 -c '
import json, sys
t = sys.stdin.read(); tag = sys.argv[1]
try:
    rows = json.loads(t); rows = rows if isinstance(rows, list) else [rows]
except ValueError:
    rows = [json.loads(l) for l in t.splitlines() if l.strip().startswith("{")]
for r in rows:
    if not isinstance(r, dict) or "serial_us_tx" not in r: continue
    st = r.get("serial_states", [])
    w3 = sum(p for k, p in st if "r3" in k)
    idle = sum(p for k, p in st if ("poll" in k or "sleep" in k or "nr7 " in k or "nr35 " in k or "nr230 " in k or "nr232 " in k))
    oncpu = sum(p for k, p in st if k == "R")
    print("%s L_us_tx=%s busy=%s on_cpu=%.1f%% r3_wait=%.1f%% idle=%.1f%% states=%s" % (tag, r["serial_us_tx"], r.get("serial_busy"), oncpu, w3, idle, st))
' "$P-$a" || true
    done ;;
  *) echo "usage: xe_rseal_ab.sh pack [BUNDLE] | run [BUNDLE] [PREFIX] | show [PREFIX]" >&2; exit 2 ;;
esac

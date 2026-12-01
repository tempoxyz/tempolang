#!/bin/bash
# xe_pp_ab.sh: the bench box A/B of TL_PIPE=1 on xe's leader
# (docs/engine/xe_pipe_roots.md step 3: xe's build provider for node/pipe.tl,
# src-tl/xe/xe_pp.tl; the provisional digest carries no root, block N + 1
# executes while r3 roots N and the sealer Z builds N's receipts root)
# against TL_XE=4 and TL_XE=4 TL_XE_RSEAL=1, on one bundle built with
# PIPE_PROPOSE=1 (TL_PIPE=0, given explicitly on every arm without the
# pipeline: xe_pipe.tl's xg_propose, as a build without it). Run from a
# checkout's root on an m4-metal-large box prepared by
# xe_box.sh setup.
#   STATE_FILES=xe FULL_R3=1 PIPE_PROPOSE=1 bash scripts/engine/xe_pp_ab.sh pack [BUNDLE]
#   sudo -E bash scripts/engine/xe_pp_ab.sh run [BUNDLE] [PREFIX]
#   bash scripts/engine/xe_pp_ab.sh show [PREFIX] [BUNDLE]   (SYMS: the bundle's symbols)
# run: the clock gate (refused by show below GATE_MIN, 3900 MHz), then w1 (a
# warm-up with the pipeline on, dropped) and b1 r1 p1 b2 r2 p2 b3 r3 p3
# interleaved (b: TL_XE=4; r: TL_XE=4 TL_XE_RSEAL=1; p: TL_XE=4
# TL_XE_RSEAL=1 TL_PIPE=1), the gate again after; every row verified
# (xe_box.sh run's VERIFY=1: Rust's replay and a STATE_FILES=full validator
# rooting with the other engine), N=3 an arm. show: xe_box.sh show of the
# rows, then each row's leader split from its node log's XP lines per
# landed transaction of busy blocks (n >= 5000: seal_us, and with TL_PIPE=1
# pp_wait_us the real seal's wait for r3's root, pp_rseal_us the real seal,
# pp_psl_us the provisional seals, pp_zw_us the real seal's wait for Z), the F
# lines' finalization us per finalized transaction,
# L's CPU (loadprof/breakdown.py serial_us_tx) and L's on-CPU / r3 roots
# wait / idle split from psamp's serial-thread samples (serial_states). The
# r3 wait is what step 3 removes from L.
# AB=1: only the two arms of the pipeline's A/B, r (A: TL_XE=4
# TL_XE_RSEAL=1 TL_PIPE=0) and p (B: the same with TL_PIPE=1), as
# w1 r1 p1 r2 p2 r3 p3. XE3=1 adds TL_XE=3's pair after each round's, t
# (TL_XE=3 TL_PIPE=0) and q (TL_XE=3 TL_PIPE=1: the same pipeline, the receipts root
# on L). EXTRA: VAR=value words appended to every arm's environment. The
# load is xe_box.sh run's (TPS; for txgen on a second box scripts/storage/load.sh's
# TXGEN_SSH, TXGEN_NODE_HOST, TXGEN_* and LOAD_ACCOUNTS, from the environment), e.g.
#   AB=1 TPS=150000 sudo -E bash scripts/engine/xe_pp_ab.sh run B pp150
#   AB=1 TPS=400000 TXGEN_SSH=<user@txgen box> TXGEN_NODE_HOST=<this box> TXGEN_PIPES=8 \
#     TXGEN_CPUS=0-47 LOAD_ACCOUNTS=625 sudo -E bash scripts/engine/xe_pp_ab.sh run B pp400
#   AB=1 bash scripts/engine/xe_pp_ab.sh show pp150 B      (the same AB and XE3 as run's)
set -eu
cmd=${1:-}; shift || true
SD=${SD:-/data/storage}
B=${1:-$SD/bundle-xe-pp}
P=${2:-pp}
ENV="TL_XE=4 TL_XE_SRC=1 TL_FULL_R3=1 TL_FULL_R3_W=4 TL_PAR=0 TL_WARM_BUILD=0 TL_BS_W=1 TL_RPC_HOLD=110000 TL_POOL_PENDING=120000${EXTRA:+ $EXTRA}"
ENV3=$(echo "$ENV" | sed 's/TL_XE=4/TL_XE=3/')
ARMS="b1 r1 p1 b2 r2 p2 b3 r3 p3"
if [ "${AB:-0}" = 1 ]; then
  ARMS=""
  for i in 1 2 3; do ARMS="$ARMS r$i p$i"; [ "${XE3:-0}" = 1 ] && ARMS="$ARMS t$i q$i"; done
fi
case $cmd in
  pack)
    [ "${PIPE_PROPOSE:-0}" = 1 ] || { echo "xe_pp_ab: pack: PIPE_PROPOSE=1 (the bundle links node/pipe.tl and xe's provider)" >&2; exit 2; }
    STATE_FILES=xe FULL_R3=1 PIPE_PROPOSE=1 bash scripts/engine/xe_box.sh pack "$B" ;;
  run)
    [ -f "$B/bin/PIPE" ] || { echo "xe_pp_ab: run: $B was not packed with PIPE_PROPOSE=1 (no bin/PIPE)" >&2; exit 2; }
    bash scripts/engine/xe_box.sh gate | tee "$SD/results/$P.gate0" || true
    for arm in w1 $ARMS; do
      case $arm in
        b*) e="$ENV TL_PIPE=0" ;;
        r*) e="$ENV TL_XE_RSEAL=1 TL_PIPE=0" ;;
        t*) e="$ENV3 TL_PIPE=0" ;;
        q*) e="$ENV3 TL_PIPE=1" ;;
        *) e="$ENV TL_XE_RSEAL=1 TL_PIPE=1" ;;
      esac
      # shellcheck disable=SC2086
      bash scripts/engine/xe_box.sh run "$P-$arm" "$B" $e
    done
    bash scripts/engine/xe_box.sh gate | tee "$SD/results/$P.gate1" || true ;;
  show)
    P=${1:-pp}
    B=${2:-$SD/bundle-xe-pp}
    bash scripts/engine/xe_box.sh show $(for a in $ARMS; do printf '%s ' "$P-$a"; done)
    for a in $ARMS; do
      log=$(cat "$SD/results/$P-$a.logname" 2>/dev/null || true)
      [ -n "$log" ] && [ -f "$log" ] || { echo "$P-$a: no node log"; continue; }
      # XP lines of busy blocks: the leader's seal and the pipeline's waits per transaction
      grep '^XP ' "$log" | tr ' ' '\n' | awk -v tag="$P-$a" '
        function add() { if (n >= 5000) { N += n; S += seal; PW += pw; RS += rs; PS += ps; ZW += zw; X += exe } }
        /^n=/ { add(); n = substr($0, 3) + 0; seal = pw = rs = ps = zw = exe = 0; next }
        /^seal_us=/ { seal = substr($0, 9) + 0 } /^exe_us=/ { exe = substr($0, 8) + 0 }
        /^pp_wait_us=/ { pw = substr($0, 12) + 0 } /^pp_rseal_us=/ { rs = substr($0, 13) + 0 }
        /^pp_psl_us=/ { ps = substr($0, 11) + 0 } /^pp_zw_us=/ { zw = substr($0, 10) + 0 }
        END { add(); if (N > 0) printf "%s busy_tx=%d seal=%.3f exe=%.3f pp_r3wait=%.3f pp_rseal=%.3f pp_pseal=%.3f pp_zwait=%.3f us/tx\n", tag, N, S / N, X / N, PW / N, RS / N, PS / N, ZW / N }'
      # F lines: the finalizations on L, us per finalized transaction
      grep '^F ' "$log" | awk -v tag="$P-$a" '
        { for (i = 1; i <= NF; i++) { if ($i ~ /^fin_us=/) F += substr($i, 8) + 0; if ($i ~ /^txs=/) T += substr($i, 5) + 0 } n++ }
        END { if (T > 0) printf "%s F_lines=%d fin_us_tx=%.3f\n", tag, n, F / T }'
      syms=${SYMS:-$(ls "$B"/*.syms 2>/dev/null | head -1)}
      # L's split as the leader profiles take it (xe_rseal_ab.sh show's)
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
  *) echo "usage: xe_pp_ab.sh pack [BUNDLE] | run [BUNDLE] [PREFIX] | show [PREFIX] [BUNDLE]" >&2; exit 2 ;;
esac

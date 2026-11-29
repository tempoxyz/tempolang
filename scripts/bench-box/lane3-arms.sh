#!/usr/bin/env bash
# One bench-box session for the lane-3 codegen-constant arms: each arm is
# origin/main (BASE) with one machine-description constant in
# src-tl/tl0c/target_zen4.tl changed and the seed rebuilt to its fixed point
# (branch wip/lane3-ab-<arm>). Runs, in priority order:
#   1. replay: scripts/bench-box/ab.sh BASE vs each arm, MODES=replay, N rounds
#      (interleaved a b / b a; 200/200 roots required on every run)
#   2. xe: scripts/engine/xe_kern.sh (kernel, PF 8, both account counts, every
#      parts config) and scripts/engine/xe_sys.sh (probe and bal, hugetlb) with
#      BASE and each XE_ARMS arm interleaved, N rounds, the arm order
#      rotating each round; one summary at the end: per config each arm's
#      median and its paired difference from BASE with a 95% interval.
# A deadline (BUDGET_MIN) skips a step that would not finish in time.
#
# usage: bash scripts/bench-box/lane3-arms.sh   (from the repository root, on
#        a box set up by scripts/bench-box/setup.sh)
# env: BASE (default 13034adadf448d9292f5e86ae71d452dc7a963da), ARMS (replay
#      arms, default "ilsmall192 loopw2 loopw3"; ilmax512 is optional), XE_ARMS
#      (default "ilsmall192 loopw2 loopw3"), N (8), BUDGET_MIN (95),
#      WORK (~/bench-box), XE=0 / REPLAY=0 (skip a step), CPU (the core the
#      xe benches pin to, default 2)
set -uo pipefail
R=$(cd "$(dirname "$0")/../.." && pwd); cd "$R"
BASE=${BASE:-13034adadf448d9292f5e86ae71d452dc7a963da}
ARMS=${ARMS:-ilsmall192 loopw2 loopw3}
XE_ARMS=${XE_ARMS:-ilsmall192 loopw2 loopw3}
N=${N:-8}; BUDGET_MIN=${BUDGET_MIN:-95}; WORK=${WORK:-$HOME/bench-box}; CPU=${CPU:-2}
export WORK
T0=$(date +%s); ID=$(date -u +%Y%m%dT%H%M%SZ); O=$WORK/lane3-arms/$ID; mkdir -p "$O"
el() { echo $(( ($(date +%s) - T0) / 60 )); }
fits() { [ $(( $(el) + $1 )) -le "$BUDGET_MIN" ] || { echo "lane3-arms: skip $2 (at $(el) min, needs ~$1 of $BUDGET_MIN)" | tee -a "$O/log"; return 1; }; }
git fetch -q origin '+refs/heads/*:refs/remotes/origin/*'
ref() { if [ "$1" = base ]; then echo "$BASE"; else echo "origin/wip/lane3-ab-$1"; fi; }
sha() { git rev-parse --verify "$(ref "$1")^{commit}"; }
echo "lane3-arms base=$BASE arms=\"$ARMS\" xe_arms=\"$XE_ARMS\" N=$N budget=${BUDGET_MIN}min out=$O" | tee "$O/log"
for a in $ARMS $XE_ARMS; do sha "$a" > /dev/null || { echo "lane3-arms: no branch for $a" >&2; exit 1; }; done

# 1. replay: ~1 min of builds and ~4 min of runs an arm at N=8 (16 runs of the
#    200-block chain); the first arm also signs and builds the synth chain
#    when WORK has none (~15 min).
if [ "${REPLAY:-1}" = 1 ]; then
  for a in $ARMS; do
    need=$(( 2 + N * 2 / 3 )); [ -s "$WORK/synth-200-16000-100000/stats.txt" ] || need=$((need + 15))
    fits "$need" "replay $a" || continue
    echo "== replay $a ($(sha "$a")) at $(el) min" | tee -a "$O/log"
    N=$N MODES=replay bash scripts/bench-box/ab.sh "$BASE" "$(ref "$a")" > "$O/replay-$a.log" 2>&1
    echo "ab.sh exit=$?" >> "$O/replay-$a.log"
    sed -n '/^== summary/,$p' "$O/replay-$a.log" | sed "s/^/$a: /" | tee -a "$O/log"
  done
fi

# 2. xe: each arm's worktree as ab.sh keeps it (WORK/src/<sha>), added here
#    when missing; one xe_kern.sh and one xe_sys.sh run (N=1) per arm a
#    round, ~1 min an arm a round.
if [ "${XE:-1}" = 1 ]; then
  arms="base $XE_ARMS"; na=$(echo $arms | wc -w)
  for a in $arms; do
    s=$(sha "$a"); t=$WORK/src/$s
    [ -d "$t" ] || git worktree add -q --detach "$t" "$s"
  done
  : > "$O/xe.runs"
  for r in $(seq 1 "$N"); do
    fits "$na" "xe round $r" || break
    set -- $arms; k=$(( (r - 1) % na )); order="${*:k+1} ${*:1:k}"
    for a in $order; do
      t=$WORK/src/$(sha "$a")
      (cd "$t" && N=1 CPU=$CPU ACCTS="20000 1000000" PFS=8 PF_PARTS=8 KECCAK=0 sh scripts/engine/xe_kern.sh) 2>&1 | grep '^round=' | sed "s/^round=1 /arm=$a round=$r /" >> "$O/xe.runs"
      (cd "$t" && CPUS=$CPU LANGS=tl BENCHES="probe bal" SIZES="1048576 16777216" PAGES=2 CELLS=32 WS=16 HOTS="0 20000" sh scripts/engine/xe_sys.sh 1) 2>&1 | grep '^round=' | sed "s/^round=1 /arm=$a round=$r /" >> "$O/xe.runs"
    done
    echo "xe round $r done at $(el) min" | tee -a "$O/log"
  done
  # per config: each arm's median ns, and arm - base paired by round (mean, 95% CI, verdict)
  awk '
    function tq(df) { split("12.706 4.303 3.182 2.776 2.571 2.447 2.365 2.306 2.262 2.228 2.201 2.179 2.160 2.145 2.131 2.120 2.110 2.101 2.093 2.086", T, " "); return df <= 0 ? 0 : (df <= 20 ? T[df] : 1.96) }
    {
      a = ""; r = ""; key = ""; x = ""
      for (i = 1; i <= NF; i++) {
        split($i, kv, "="); f = kv[1]
        if (f == "arm") a = kv[2]; else if (f == "round") r = kv[2]
        else if (f == "ns" || f == "ns_tx") x = kv[2]
        else if (f ~ /^(ok|revert|slow|inv|err|huge_mb|got|cpu_ns|min_ns|touts|txs)$/) continue
        else key = key " " $i
      }
      if (x == "" || a == "") next
      if (!(key in seen)) { seen[key] = 1; keys[++nk] = key }
      if (!(a in sa)) { sa[a] = 1; arms[++na] = a }
      c = ++n[key, a]; v[key, a, c] = x + 0; byr[key, a, r] = x + 0
      if (r + 0 > maxr) maxr = r + 0
    }
    function med(key, a,   k, i, j, t, b) {
      k = n[key, a]; for (i = 1; i <= k; i++) b[i] = v[key, a, i]
      for (i = 1; i <= k; i++) for (j = i + 1; j <= k; j++) if (b[j] < b[i]) { t = b[i]; b[i] = b[j]; b[j] = t }
      return k ? b[int((k + 1) / 2)] : 0
    }
    END {
      for (q = 1; q <= nk; q++) {
        key = keys[q]; mb = med(key, "base"); printf "xe%s base med=%.3f n=%d\n", key, mb, n[key, "base"]
        for (p = 1; p <= na; p++) {
          a = arms[p]; if (a == "base") continue
          m = 0; s = 0; ss = 0
          for (r = 1; r <= maxr; r++) if (((key, a, r) in byr) && ((key, "base", r) in byr)) { d = byr[key, a, r] - byr[key, "base", r]; m++; s += d; ss += d * d }
          mu = m ? s / m : 0; sd = m > 1 ? sqrt((ss - m * mu * mu) / (m - 1)) : 0; if (sd != sd) sd = 0
          h = m > 1 ? tq(m - 1) * sd / sqrt(m) : 0
          vd = (mu - h > 0) ? "slower" : ((mu + h < 0) ? "faster" : "noise")
          printf "xe%s %s med=%.3f d=%+.3f (%+.2f%%) ci=[%.3f, %.3f] n=%d %s\n", key, a, med(key, a), mu, mb ? 100 * mu / mb : 0, mu - h, mu + h, m, vd
        }
      }
    }' "$O/xe.runs" | tee "$O/xe.summary" | tee -a "$O/log"
fi
echo "lane3-arms done in $(el) min: $O" | tee -a "$O/log"

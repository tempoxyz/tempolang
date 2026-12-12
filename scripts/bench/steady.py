#!/usr/bin/env python3
# steady.py: the steady-state numbers of one bench run, and the A/B summary of
# many (scripts/bench/ab.sh; docs/BENCH.md).
#
#   steady.py run BLOCKS.jsonl            one run's window: key=value on one line
#   steady.py sum RUNS.tsv                arms' mean/sd/CI and paired B-A
#
# run: BLOCKS.jsonl is load_sum.py's (number, timestamp_ms, txs, ...: the
# blocks of a load phase, in order). The window is time-based so it means the
# same for every arm: from the first block with a transaction + WARM_S (10)
# to the last block with a transaction - DRAIN_S (5): txgen's key derivation,
# the ramp to full blocks and the pool's drain stay outside it, and a change
# that makes blocks smaller or larger is not hidden by a fill rule. Prints
# blocks (in the window), span_s, tps (transactions of the window's blocks
# after its first, over its first-to-last timestamp span: the primary
# number), eq_block_ms (the time a full block, FULL_TXS (32260) transfers,
# takes at that tps: 1000 * FULL_TXS / tps, so 300k tps is 107.53 ms; tps
# restated, not hit by how many empty or partial blocks the window holds),
# block_mean_ms (span / intervals, empty blocks
# included), block_p50_ms, block_p90_ms, block_p99_ms, fill (mean
# transactions of a non-empty block), empty (blocks with none in the window),
# stalls (intervals over twice the median: proposals that waited for
# transactions; sum flags an arm with any as FEED-BOUND).
#
# sum: RUNS.tsv lines "round arm tag tps eq_block_ms p50 p90 gate_mhz valid
# [run_mhz [stalls]]" (ab.sh writes them; eq_block_ms is recomputed from tps). For each arm: n, mean, sd, CV and the 95% interval of
# the mean (Student t) of tps and block_mean_ms, the median p50/p90, the
# lowest gate; then, when there are two arms, B - A paired by round (mean,
# 95% interval, % of A) and a verdict: win/loss only when the interval
# excludes zero, else noise. Rows whose valid is not 1 are listed, not used,
# and so are slow-clock rows: run_mhz more than MHZ_DROP (3) % below the
# median run_mhz of the valid rows (a box whose cores ran slower that run,
# e.g. 3207 beside 3345-3423 MHz: -5.4%, its tps 329k beside 411-430k); the
# paired B - A uses only rounds where both arms are kept.
import json, math, os, sys

FULL = float(os.environ.get("FULL_TXS", 32260))

T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365,
       8: 2.306, 9: 2.262, 10: 2.228, 11: 2.201, 12: 2.179, 15: 2.131, 20: 2.086, 30: 2.042}
def t95(df):
    if df <= 0: return float("nan")
    k = max(x for x in T95 if x <= df); return T95[k]

def run(path, warm, drain):
    bl = []
    for l in open(path):
        l = l.strip()
        if l:
            try: bl.append(json.loads(l))
            except ValueError: pass
    tx = [b for b in bl if b["txs"] > 0]
    if len(tx) < 3:
        print("blocks=0 error=no_blocks"); return 1
    t0 = tx[0]["timestamp_ms"] + warm * 1000; t1 = tx[-1]["timestamp_ms"] - drain * 1000
    k = [b for b in bl if t0 <= b["timestamp_ms"] <= t1]
    if len(k) < 3:
        print("blocks=%d error=short_window" % len(k)); return 1
    span = (k[-1]["timestamp_ms"] - k[0]["timestamp_ms"]) / 1000.0
    n = sum(b["txs"] for b in k[1:])
    iv = sorted(b["timestamp_ms"] - a["timestamp_ms"] for a, b in zip(k, k[1:]))
    q = lambda p: iv[min(len(iv) - 1, int(len(iv) * p))]
    full = [b["txs"] for b in k if b["txs"] > 0]; fill = sum(full) / len(full)
    tps = n / span
    # stalls: intervals over twice the median. With a full pool none come
    # (Dec 12 2026: 0 in 10 runs at TPS=480000); each one is a proposal that
    # waited ~140-200 ms for transactions (the P line's pace_ms), so the
    # generator, not the node, set part of the window
    st = sum(1 for x in iv if x > 2 * q(.5))
    print("blocks=%d span_s=%.2f tps=%.1f eq_block_ms=%.2f block_mean_ms=%.2f block_p50_ms=%d block_p90_ms=%d block_p99_ms=%d fill=%.0f empty=%d stalls=%d"
          % (len(k), span, tps, FULL * 1000 / tps, span * 1000 / len(iv), q(.5), q(.9), q(.99),
             fill, sum(1 for b in k if b["txs"] == 0), st))
    return 0

def stats(v):
    n = len(v); m = sum(v) / n if n else float("nan")
    sd = math.sqrt(sum((x - m) ** 2 for x in v) / (n - 1)) if n > 1 else 0.0
    h = t95(n - 1) * sd / math.sqrt(n) if n > 1 else float("nan")
    return n, m, sd, h

def med(v):
    v = sorted(v); n = len(v)
    return (v[n // 2] if n % 2 else (v[n // 2 - 1] + v[n // 2]) / 2) if n else float("nan")

def summ(path):
    rows = []; bad = []
    for l in open(path):
        f = l.split()
        if len(f) < 9 or f[0].startswith("#"): continue
        tps = float(f[3])
        r = dict(round=int(f[0]), arm=f[1], tag=f[2], tps=tps, ms=FULL * 1000 / tps if tps > 0 else float("nan"),
                 p50=float(f[5]), p90=float(f[6]), gate=f[7], valid=f[8],
                 mhz=float(f[9]) if len(f) > 9 and f[9] not in ("", "-") else 0.0,
                 stalls=int(f[10]) if len(f) > 10 and f[10].isdigit() else 0)
        (rows if r["valid"] == "1" else bad).append(r)
    mz = [r["mhz"] for r in rows if r["mhz"] > 0]; slow = []
    if len(mz) >= 3:
        lim = med(mz) * (1 - float(os.environ.get("MHZ_DROP", 3)) / 100)
        slow = [r for r in rows if 0 < r["mhz"] < lim]
        rows = [r for r in rows if r not in slow]
    arms = []
    for r in rows:
        if r["arm"] not in arms: arms.append(r["arm"])
    print("%-10s %3s %10s %8s %6s %9s   %9s %7s %8s %6s %6s %6s" % ("arm", "n", "tps", "sd", "cv%", "ci95", "eq_blk_ms", "sd", "ci95", "p50", "p90", "gate"))
    for a in arms:
        rs = [r for r in rows if r["arm"] == a]
        n, m, sd, h = stats([r["tps"] for r in rs]); _, mm, msd, mh = stats([r["ms"] for r in rs])
        gates = [int(float(r["gate"])) for r in rs if r["gate"] not in ("", "-")]
        print("%-10s %3d %10.1f %8.1f %6.2f %9.1f   %9.2f %7.2f %8.2f %6.0f %6.0f %6s" % (a, n, m, sd, 100 * sd / m if m else 0, h, mm, msd, mh,
              med([r["p50"] for r in rs]), med([r["p90"] for r in rs]), min(gates) if gates else "-"))
        mz = [r["mhz"] for r in rs if r["mhz"] > 0]
        print("%-10s     tps runs: %s  spread %.2f%%  run_mhz %s" % ("", " ".join("%.1fk" % (r["tps"] / 1000) for r in rs),
              100 * (max(r["tps"] for r in rs) - min(r["tps"] for r in rs)) / m if m else 0,
              "%.0f-%.0f" % (min(mz), max(mz)) if mz else "-"))
        ns = [r["stalls"] for r in rs if r["stalls"] > 0]
        if ns:
            print("%-10s     FEED-BOUND: %d of %d runs had stalled blocks in the window (%d in all): the pool ran short of a"
                  " block, so txgen set part of the tps; raise TPS (docs/BENCH.md)" % ("", len(ns), n, sum(ns)))
    if len(arms) >= 2:
        a, b = arms[0], arms[1]
        A = {r["round"]: r for r in rows if r["arm"] == a}; B = {r["round"]: r for r in rows if r["arm"] == b}
        rr = sorted(set(A) & set(B))
        for key, name in (("tps", "tps"), ("ms", "eq_block_ms")):
            d = [B[i][key] - A[i][key] for i in rr]
            if len(d) < 2:
                print("%s - %s %s: %d paired rounds, no interval" % (b, a, name, len(d))); continue
            n, m, sd, h = stats(d); base = sum(A[i][key] for i in rr) / len(rr)
            lo, hi = m - h, m + h
            good = (lo > 0) if key == "tps" else (hi < 0); badv = (hi < 0) if key == "tps" else (lo > 0)
            print("%s - %s %s: %+.2f (%+.2f%%) 95%% [%+.2f, %+.2f] over %d pairs: %s" % (b, a, name, m, 100 * m / base, lo, hi, n,
                  "win" if good else "loss" if badv else "noise"))
    for r in bad:
        print("excluded (valid=%s): %s tps=%.1f gate=%s" % (r["valid"], r["tag"], r["tps"], r["gate"]))
    for r in slow:
        print("excluded (slow clock: run_mhz %.0f, under %.0f): %s tps=%.1f" % (r["mhz"], lim, r["tag"], r["tps"]))
    return 0

if __name__ == "__main__":
    import os
    if len(sys.argv) >= 3 and sys.argv[1] == "run":
        sys.exit(run(sys.argv[2], float(os.environ.get("WARM_S", 10)), float(os.environ.get("DRAIN_S", 5))))
    if len(sys.argv) >= 3 and sys.argv[1] == "sum":
        sys.exit(summ(sys.argv[2]))
    sys.stderr.write("usage: steady.py run BLOCKS.jsonl | sum RUNS.tsv\n"); sys.exit(2)

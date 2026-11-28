#!/usr/bin/env python3
"""Per-transaction CPU budget check over storage results (docs/ENGINE.md section 4).

  python3 -I scripts/bench-box/budget.py <results.jsonl>... [--impl tempolang@disk3]

For each load run (one run id: a cold and a warm phase on one node) it
derives node CPU per included transaction:

  cpu_us_per_tx = load.cpu_ms * 1000 / ((load_cold.tps + load_warm.tps) * DURATION)

load.cpu_ms is the node's CPU over both phases (cgroup usage), and each
phase includes tps * DURATION transactions (DURATION 90 s unless the
environment says otherwise). The budget comes from scripts/bench-box/budget.txt
(ENGINE.md's 80 us of CPU per transaction: 100,000 tx/s on 8 cores). Exit 1
when the median over the runs of an implementation the check covers exceeds
its budget; Rust rows are printed for reference and never fail.
"""
import json, os, statistics, sys

here = os.path.dirname(os.path.abspath(__file__))
budget = {}
for line in open(os.path.join(here, "budget.txt")):
    line = line.split("#", 1)[0].split()
    if len(line) == 2:
        budget[line[0]] = float(line[1])
cap = budget["node_cpu_us_per_tx"]
dur = float(os.environ.get("DURATION", "90"))
args = [a for a in sys.argv[1:] if not a.startswith("--")]
check = [a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--impl=")] or ["tempolang@disk3"]
if not args:
    sys.exit("usage: budget.py <results.jsonl>... [--impl=<impl>]")
runs = {}
for f in args:
    for line in open(f):
        try:
            d = json.loads(line)
        except ValueError:
            continue
        key = (f, d.get("impl"), d.get("dataset"), d.get("run"))
        m = d.get("axis", "") + "." + d.get("metric", "")
        if m in ("load.cpu_ms", "load.ok", "load_cold.tps", "load_warm.tps"):
            runs.setdefault(key, {})[m] = d.get("value")
per = {}
for (f, impl, ds, run), r in runs.items():
    if r.get("load.ok") != 1 or not all(k in r for k in ("load.cpu_ms", "load_cold.tps", "load_warm.tps")):
        continue
    txs = (r["load_cold.tps"] + r["load_warm.tps"]) * dur
    if txs > 0:
        per.setdefault((os.path.basename(f), impl, ds), []).append(r["load.cpu_ms"] * 1000.0 / txs)
bad = 0
for (f, impl, ds), v in sorted(per.items()):
    med = statistics.median(v)
    gated = impl in check
    over = gated and med > cap
    bad += over
    print("budget: %-10s %-16s %-10s node CPU %6.1f us/tx [%s] n=%d, budget %g%s" % (
        f, impl, ds, med, "-".join("%.1f" % x for x in (min(v), max(v))), len(v), cap,
        ": OVER %.2fx" % (med / cap) if over else (": ok" if gated else " (reference)")))
sys.exit(1 if bad else 0)

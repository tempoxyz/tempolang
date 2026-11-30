#!/usr/bin/env python3
# The load axis's per-phase summary (scripts/storage/load.sh): the blocks after
# head <lo> up to the node's head now, read over its RPC, written to <out>.jsonl
# (number, timestamp_ms, txs, gas, hash: scripts/engine/xe_chain_check.py ties
# them to the chain a validator replayed), then over the blocks after the first 5
# (bench-e2e.nu's warmup) up to the last one with a transaction (txgen stops
# early when one of its transactions misses inclusion): tps and mgas_s (the
# kept blocks after the first, over the first-to-last kept timestamp span),
# block time p50/p99, read_b_per_tx (<read bytes> over the kept transactions),
# and span_s, the window measured. LOAD_TRIM_IDLE=1 (load.sh's WORKLOAD=cold)
# first drops the blocks before the first with a transaction, so a phase whose
# txgen spends its first seconds deriving keys is measured from its first
# transfer (without it those empty blocks past the 5 count in the span).
#   load_sum.py <rpc url> <lo> <read bytes> <out>
import json, os, sys, urllib.request
url, lo, rd, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
def rpc(m, p):
    r = urllib.request.Request(url, json.dumps({"jsonrpc": "2.0", "id": 1, "method": m, "params": p}).encode(), {"content-type": "application/json"})
    return json.load(urllib.request.urlopen(r, timeout=30))["result"]
hi = int(rpc("eth_blockNumber", []), 16)
bl = []
with open(out + ".jsonl", "w") as f:
    for n in range(lo + 1, hi + 1):
        b = rpc("eth_getBlockByNumber", [hex(n), False])
        ms = b.get("timestampMillisPart")
        r = {"number": n, "timestamp_ms": int(b["timestamp"], 16) * 1000 + (int(ms, 16) if ms else 0),
             "txs": len(b.get("transactions") or []), "gas": int(b["gasUsed"], 16), "hash": b.get("hash")}
        bl.append(r); f.write(json.dumps(r) + "\n")
k = bl
if os.environ.get("LOAD_TRIM_IDLE") == "1":
    k = bl[next((i for i, b in enumerate(bl) if b["txs"]), len(bl)):]
k = k[5:]
while k and k[-1]["txs"] == 0:
    k.pop()
span = (k[-1]["timestamp_ms"] - k[0]["timestamp_ms"]) / 1000 if len(k) > 1 else 0
tx = sum(b["txs"] for b in k[1:]); gas = sum(b["gas"] for b in k[1:])
bt = sorted(b["timestamp_ms"] - a["timestamp_ms"] for a, b in zip(k, k[1:]))
q = lambda p: bt[min(len(bt) - 1, int(len(bt) * p))] if bt else ""
print("blocks", len(k)); print("txs", tx); print("span_s", round(span, 1))
print("tps", round(tx / span, 1) if span else ""); print("mgas_s", round(gas / span / 1e6, 2) if span else "")
print("block_p50_ms", q(0.5)); print("block_p99_ms", q(0.99))
print("read_b_per_tx", round(rd / tx, 1) if tx else "")

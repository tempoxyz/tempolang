#!/usr/bin/env python3
# The load axis's per-phase summary (scripts/storage/load.sh): the blocks after
# head <lo> up to the node's head now, read over its RPC, written to <out>.jsonl
# (number, timestamp_ms, txs, gas, hash: scripts/engine/xe_chain_check.py ties
# them to the chain a validator replayed), then over the blocks after the first 5
# (bench-e2e.nu's warmup) up to the last one with a transaction (txgen stops
# early when one of its transactions misses inclusion): tps and mgas_s (the
# kept blocks after the first, over the first-to-last kept timestamp span),
# block time p50/p99, read_b_per_tx (<read bytes> over the kept transactions),
# and span_s, the window measured. LOAD_TRIM_IDLE=1 (load.sh's default; 0 keeps
# them) first drops the blocks before the first with a transaction, so a phase whose
# txgen spends its first seconds deriving keys is measured from its first
# transfer (without it those empty blocks past the 5 count in the span).
# LOAD_CPU=<file> ("<ms> <usage_usec>" lines: the node cgroup's cpu.stat over
# the phase, load.sh): cpu_us_tx, its CPU from the first kept block's
# timestamp to the last's (each interpolated between the samples around it)
# over the transactions tps counts, and cpu_cores, that CPU over the span.
# <out>.win: the window's first and last kept block timestamps (ms), which
# diskio.py sum measures the device over.
# A block the node no longer serves (eth_getBlockByNumber null: its summary
# ring dropped the oldest blocks of a long phase) is taken from <out>.follow,
# which load_sum.py --follow <rpc url> <lo> <out> appends each block to as it
# lands (load.sh runs it over the phase for a node without a block store),
# or with LOAD_SUM_STORE from the node's block store (below); missing_blocks
# counts blocks in neither, and the window starts after the last of them.
#   load_sum.py <rpc url> <lo> <read bytes> <out>
import json, os, sys, time, urllib.request
def rpc(m, p):
    r = urllib.request.Request(url, json.dumps({"jsonrpc": "2.0", "id": 1, "method": m, "params": p}).encode(), {"content-type": "application/json"})
    return json.load(urllib.request.urlopen(r, timeout=30))["result"]
def row(n, b):
    ms = b.get("timestampMillisPart")
    return {"number": n, "timestamp_ms": int(b["timestamp"], 16) * 1000 + (int(ms, 16) if ms else 0),
            "txs": len(b.get("transactions") or []), "gas": int(b["gasUsed"], 16), "hash": b.get("hash")}
if sys.argv[1:2] == ["--follow"]:
    url, n, out = sys.argv[2], int(sys.argv[3]), sys.argv[4]
    with open(out + ".follow", "w") as f:
        while True:
            try:
                hi = int(rpc("eth_blockNumber", []), 16)
                while n < hi:
                    b = rpc("eth_getBlockByNumber", [hex(n + 1), False])
                    if b is None:
                        break
                    n += 1; f.write(json.dumps(row(n, b)) + "\n"); f.flush()
            except (OSError, ValueError, KeyError):
                pass
            time.sleep(0.5)
url, lo, rd, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
seen = {}
try:
    for l in open(out + ".follow"):
        try:
            r = json.loads(l); seen[r["number"]] = r
        except (ValueError, KeyError):
            pass
except OSError:
    pass
# LOAD_SUM_STORE=<journal.blocks>: a block RPC no longer answers is read
# from the node's block store instead, as the node's RPC writes it
# (load_qrpc.py build), so load.sh need not follow the phase over the
# node's RPC: each follow read had the node write a block's transaction
# hashes on its own cores during the phase measured. store_blocks counts them.
st = None; nst = 0
if os.environ.get("LOAD_SUM_STORE"):
    import importlib.util, tempfile
    _sp = importlib.util.spec_from_file_location("load_qrpc", os.path.join(os.path.dirname(os.path.abspath(__file__)), "load_qrpc.py"))
    lq = importlib.util.module_from_spec(_sp); _sp.loader.exec_module(lq)
    km = lq.keccak_lib(tempfile.mkdtemp(prefix="lsum."))
    st = lq.Store(os.environ["LOAD_SUM_STORE"])
hi = int(rpc("eth_blockNumber", []), 16)
bl = []; miss = 0; last_miss = lo
with open(out + ".jsonl", "w") as f:
    for n in range(lo + 1, hi + 1):
        b = rpc("eth_getBlockByNumber", [hex(n), False])
        r = row(n, b) if b is not None else seen.get(n)
        if r is None and st is not None:
            rec = st.get(n)
            try:
                r = row(n, lq.build(rec[0], rec[1], km)) if rec else None
            except (IndexError, ValueError):
                r = None
            nst += r is not None
        if r is None:
            miss += 1; last_miss = n
            continue
        bl.append(r); f.write(json.dumps(r) + "\n")
bl = [b for b in bl if b["number"] > last_miss]
print("missing_blocks", miss)
if st is not None:
    print("store_blocks", nst)
k = bl
if os.environ.get("LOAD_TRIM_IDLE", "1") != "0":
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
def cpu_at(sm, t):
    for (t0, u0), (t1, u1) in zip(sm, sm[1:]):
        if t0 <= t <= t1:
            return u0 + (u1 - u0) * (t - t0) / (t1 - t0) if t1 > t0 else u0
    return None
cu = None
if os.environ.get("LOAD_CPU") and len(k) > 1:
    try:
        sm = [tuple(int(x) for x in l.split()) for l in open(os.environ["LOAD_CPU"]) if len(l.split()) == 2]
    except (OSError, ValueError):
        sm = []
    a, b = cpu_at(sm, k[0]["timestamp_ms"]), cpu_at(sm, k[-1]["timestamp_ms"])
    if a is not None and b is not None:
        cu = b - a
print("cpu_us_tx", round(cu / tx, 2) if cu is not None and tx else "")
# the window measured, for diskio.py sum (load.sh): <out>.win "t0_ms t1_ms"
if len(k) > 1:
    with open(out + ".win", "w") as f:
        f.write("%d %d\n" % (k[0]["timestamp_ms"], k[-1]["timestamp_ms"]))
print("cpu_cores", round(cu / 1e6 / span, 2) if cu is not None and span else "")

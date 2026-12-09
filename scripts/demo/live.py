#!/usr/bin/env python3
"""Live terminal readout of a tempolang node under load (scripts/demo/demo.sh).

Polls the node's JSON-RPC once a second: eth_blockNumber, then one batch of
eth_getHeaderByNumber and eth_getBlockTransactionCountByNumber for every new
block (small answers, no transaction lists; two round trips a second, which
the node answers beside 300k eth_sendRawTransaction a second). Prints one line a second: block height, the
newest block's transactions, tx/s over the last 5 s of block timestamps, and
the running total since the first block that carried transactions.

  live.py URL [STOP_FILE]   ends when STOP_FILE exists, or 8 s after the load
                            went quiet (no transactions in new blocks)
LIVE_TARGET: the offered rate the bar is drawn against (300000).
LIVE_CSV: write every block (number,timestamp_ms,txs). LIVE_SUM: write
"blocks=N total_txs=M" at the end.
"""
import json, os, sys, time, urllib.request

url = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:18545"
stop = sys.argv[2] if len(sys.argv) > 2 else None
target = int(os.environ.get("LIVE_TARGET", "300000"))
csv = open(os.environ["LIVE_CSV"], "w") if os.environ.get("LIVE_CSV") else None
tty = sys.stdout.isatty() or os.environ.get("LIVE_COLOR") == "1"
B, D, G, C, R = ("\033[1m", "\033[2m", "\033[32m", "\033[36m", "\033[0m") if tty else ("",) * 5


def post(body):
    req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def rpc(method, params):
    return post({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).get("result")


def blocks_of(lo, hi):
    """(number, timestamp_ms, txs) of blocks lo..hi, one batch request"""
    body = []
    for n in range(lo, hi + 1):
        body.append({"jsonrpc": "2.0", "id": 2 * n, "method": "eth_getHeaderByNumber", "params": [hex(n)]})
        body.append({"jsonrpc": "2.0", "id": 2 * n + 1, "method": "eth_getBlockTransactionCountByNumber", "params": [hex(n)]})
    got = {a.get("id"): a.get("result") for a in post(body)}
    out = []
    for n in range(lo, hi + 1):
        h, c = got.get(2 * n) or {}, got.get(2 * n + 1)
        if not h.get("timestamp"):
            break
        ms = h.get("timestampMillisPart")
        out.append((n, int(h["timestamp"], 16) * 1000 + (int(ms, 16) if ms else 0), int(c, 16) if c else 0))
    return out


def bar(v, width=30):
    f = max(0, min(width, int(round(width * v / target)))) if target else 0
    return G + "\u2588" * f + D + "\u2591" * (width - f) + R


def fmt(n):
    return f"{int(n):,}"


def stopped():
    return stop and os.path.exists(stop)


print(f"{D}waiting for the node's RPC at {url} ...{R}", flush=True)
while True:
    if stopped():
        sys.exit(1)
    try:
        last = int(rpc("eth_blockNumber", []), 16)
        break
    except Exception:
        time.sleep(1)
print(f"{D}node up at block {last}; waiting for the load ...{R}", flush=True)
hdr = f"{B}{'time':>5}  {'height':>8}  {'txs/block':>9}  {'tx/s (5 s)':>11}  {'total txs':>12}{R}"
blocks, total, t0, quiet_since, started, nl = [], 0, None, None, False, 0
while not stopped():
    tick = time.time()
    new = []
    try:
        head = int(rpc("eth_blockNumber", []), 16)
        if head > last:
            new = blocks_of(last + 1, min(head, last + 128))
            if new:
                last = new[-1][0]
    except Exception:
        pass
    for n, ts, c in new:
        if c and not started:
            started, t0 = True, time.time()
            print(hdr, flush=True)
        if started:
            blocks.append((n, ts, c))
            total += c
            if csv:
                csv.write(f"{n},{ts},{c}\n")
                csv.flush()
    if started:
        busy = any(c for _, _, c in new)
        quiet_since = None if busy else (quiet_since or time.time())
        if quiet_since and time.time() - quiet_since > 8:
            break
        tail = [b for b in blocks if b[1] >= blocks[-1][1] - 5000]
        win = blocks[-1][1] - tail[0][1]
        # the window's transactions after its first block, over the span they took
        tps = sum(c for _, _, c in tail[1:]) * 1000 / win if win >= 1000 else None
        el = int(time.time() - t0)
        rate = f"{C}{B}{fmt(tps):>11}{R}" if tps is not None else f"{D}{'...':>11}{R}"
        print(f"{el:>4}s  {blocks[-1][0]:>8}  {fmt(blocks[-1][2]):>9}  {rate}  {fmt(total):>12}  {bar(tps or 0)}", flush=True)
        nl += 1
        if nl % 20 == 0:
            print(hdr, flush=True)
    time.sleep(max(0.0, 1 - (time.time() - tick)))
# trailing empty blocks are not part of the load
while blocks and blocks[-1][2] == 0:
    blocks.pop()
if len(blocks) > 1:
    span = (blocks[-1][1] - blocks[0][1]) / 1000
    rate = sum(c for _, _, c in blocks[1:]) / span if span > 0 else 0
    print(f"{D}live: {len(blocks)} blocks, {fmt(total)} txs, {fmt(rate)} tx/s over {span:.1f} s of block time{R}", flush=True)
if os.environ.get("LIVE_SUM"):
    with open(os.environ["LIVE_SUM"], "w") as f:
        f.write(f"blocks={len(blocks)} total_txs={total}\n")

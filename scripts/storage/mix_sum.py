#!/usr/bin/env python3
# The transaction mix a load landed (scripts/storage/load.sh LOAD_AFTER, e.g.
# PRESET=realmix): every transaction of blocks FROM..head over RPC, classed by
# its shape and counted with its receipt's status and gas.
#   mix_sum.py <url> [FROM]        (FROM: 1)
# A class is "<nonce>/<fee>/<calls>/<fn>": nonce expiring (nonce key 2^256-1),
# protocol (key 0) or 2d (any other key); fee pathusd, other (a non-default fee
# token) or sponsored (a fee payer's signature); calls the number of calls; fn
# the first call's selector (transfer, memo for transferWithMemo, or the hex).
# stdout: "class <c> txs <n> pct <p> reverted <r> gas <mean>" per class, most
# first, then "total txs <n> reverted <r> gas <mean>".
import json, sys, urllib.request
from collections import defaultdict

PATHUSD = "0x20c0000000000000000000000000000000000000"
EXPIRING = (1 << 256) - 1
SEL = {"0xa9059cbb": "transfer", "0x95777d59": "memo", "0x40c10f19": "mint"}


def rpc(url, method, params):
    req = urllib.request.Request(url, json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
                                 {"content-type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)["result"]


def klass(t):
    nk = int(t.get("nonceKey") or "0x0", 16)
    nonce = "expiring" if nk == EXPIRING else "protocol" if nk == 0 else "2d"
    if t.get("feePayerSignature"):
        fee = "sponsored"
    else:
        fee = "pathusd" if (t.get("feeToken") or PATHUSD).lower() == PATHUSD else "other"
    calls = t.get("calls") or [{"input": t.get("input") or "0x"}]
    inp = calls[0].get("input") or calls[0].get("data") or "0x"
    return f"{nonce}/{fee}/{len(calls)}/{SEL.get(inp[:10], inp[:10])}"


def main():
    url = sys.argv[1]
    first = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    head = int(rpc(url, "eth_blockNumber", []), 16)
    n = defaultdict(int); rev = defaultdict(int); gas = defaultdict(int)
    for b in range(first, head + 1):
        txs = rpc(url, "eth_getBlockByNumber", [hex(b), True])["transactions"]
        if not txs:
            continue
        rcs = {r["transactionHash"]: r for r in rpc(url, "eth_getBlockReceipts", [hex(b)])}
        for t in txs:
            c = klass(t); r = rcs.get(t["hash"], {})
            n[c] += 1; gas[c] += int(r.get("gasUsed") or "0x0", 16)
            rev[c] += int(r.get("status") or "0x1", 16) == 0
    tot = sum(n.values()) or 1
    for c in sorted(n, key=lambda c: -n[c]):
        print(f"class {c} txs {n[c]} pct {100 * n[c] / tot:.1f} reverted {rev[c]} gas {gas[c] // n[c]}")
    print(f"total txs {sum(n.values())} reverted {sum(rev.values())} gas {sum(gas.values()) // tot}")


main()

#!/usr/bin/env python3
# tests/xe/evict_send.sh's reader: on the lone validator's RPC (port argv[1])
# the oldest blocks it holds whole (walking up while a block's receipts are
# gone), read again and again as the filer evicts them, over one keep-alive
# connection, until the file argv[3] exists. Each batch asks
#   [eth_getBlockByNumber(n, true), eth_getBlockReceipts(n),
#    eth_getBlockTransactionCountByNumber(n)]
# in one request (one moment of the store) and must be whole or null, never
# two records mixed: the block's number n, each transaction's blockNumber
# and blockHash the block's, one receipt per transaction in order with its
# hash and the block's hash, the count the block's; then, in a second
# request, the block by hash (null or block n) and its first transactions
# and receipts by hash (null or that block's). Every 16th batch the head:
# eth_blockNumber's block readable with a receipt for each transaction.
# Writes "<checks> <torn> <nulls> <head checks> <head failures>" to
# argv[2] + ".evr" (each second and at the end), each torn or failed answer
# a line in argv[2] + ".evbad".
import http.client, json, os, sys, time
port, pfx, stop = int(sys.argv[1]), sys.argv[2], sys.argv[3]
conn = None
def call(body):
    global conn
    for _ in range(3):
        try:
            if conn is None:
                conn = http.client.HTTPConnection("127.0.0.1", port, timeout=30)
            conn.request("POST", "/", json.dumps(body), {"content-type": "application/json"})
            r = conn.getresponse()
            return json.loads(r.read())
        except Exception:
            try:
                conn.close()
            except Exception:
                pass
            conn = None
            time.sleep(0.05)
    return None
def req(i, m, p):
    return {"jsonrpc": "2.0", "id": i, "method": m, "params": p}
def res(a, i):
    if not isinstance(a, list):
        return "none", None
    for x in a:
        if isinstance(x, dict) and x.get("id") == i:
            if "result" not in x:
                return "none", None
            return ("null", None) if x["result"] is None else ("ok", x["result"])
    return "none", None
c = t = z = hc = hb = 0
bad = open(pfx + ".evbad", "a")
def torn(n, what):
    global t
    t += 1
    bad.write("block %d: %s\n" % (n, what[:400]))
    bad.flush()
def check(n):
    global c, z
    hx = hex(n)
    a = call([req(1, "eth_getBlockByNumber", [hx, True]), req(2, "eth_getBlockReceipts", [hx]), req(3, "eth_getBlockTransactionCountByNumber", [hx])])
    if a is None:
        return
    kb, b = res(a, 1)
    kr, r = res(a, 2)
    kc, cnt = res(a, 3)
    c += 3
    z += [kb, kr, kc].count("null")
    if kb != "ok":
        return
    h = b.get("hash")
    txs = b.get("transactions", [])
    if b.get("number") != hx or any(x.get("blockNumber") != hx or x.get("blockHash") != h for x in txs):
        return torn(n, "block mixed: " + json.dumps(b)[:300])
    if kc == "ok" and cnt != hex(len(txs)):
        torn(n, "count %s for %d transactions" % (cnt, len(txs)))
    if kr == "ok":
        if len(r) != len(txs) or any(r[i].get("blockHash") != h or r[i].get("transactionHash") != txs[i].get("hash") for i in range(len(r))):
            torn(n, "receipts not block %s's (%d transactions, %d receipts)" % (h, len(txs), len(r)))
    q = [req(4, "eth_getBlockByHash", [h, False])]
    for j, x in enumerate(txs[:3]):
        q.append(req(10 + 2 * j, "eth_getTransactionByHash", [x["hash"]]))
        q.append(req(11 + 2 * j, "eth_getTransactionReceipt", [x["hash"]]))
    a = call(q)
    if a is None:
        return
    k, bh = res(a, 4)
    c += 1
    if k == "null":
        z += 1
    elif k == "ok" and bh.get("number") != hx:
        torn(n, "block by hash %s: %s" % (h, json.dumps(bh)[:300]))
    for j in range(len(txs[:3])):
        for i in (10 + 2 * j, 11 + 2 * j):
            k, y = res(a, i)
            c += 1
            if k == "null":
                z += 1
            elif k == "ok" and (y.get("blockHash") != h or y.get("blockNumber") != hx):
                torn(n, "transaction %s by hash: %s" % (txs[j]["hash"], json.dumps(y)[:300]))
def head_check():
    global hc, hb
    a = call([req(1, "eth_blockNumber", [])])
    k, bn = res(a, 1)
    if k != "ok":
        return
    a = call([req(1, "eth_getBlockByNumber", [bn, False])])
    k, b = res(a, 1)
    hc += 1
    if k != "ok":
        hb += 1
        bad.write("head %s: %s\n" % (bn, k))
        return
    q = [req(i + 1, "eth_getTransactionReceipt", [x]) for i, x in enumerate(b.get("transactions", []))]
    if not q:
        return
    a = call(q)
    for i in range(len(q)):
        k, _ = res(a, i + 1)
        hc += 1
        if k != "ok":
            hb += 1
            bad.write("head %s tx %d: no receipt\n" % (bn, i))
def say():
    with open(pfx + ".evr.tmp", "w") as f:
        f.write("%d %d %d %d %d\n" % (c, t, z, hc, hb))
    os.replace(pfx + ".evr.tmp", pfx + ".evr")
lo, k, said = 1, 0, time.time()
while not os.path.exists(stop):
    a = call([req(1, "eth_blockNumber", [])])
    kk, bn = res(a, 1)
    if kk != "ok" or int(bn, 16) == 0:
        time.sleep(0.2)
        continue
    hd = int(bn, 16)
    while lo < hd:
        kk, _ = res(call([req(1, "eth_getBlockReceipts", [hex(lo)])]), 1)
        if kk != "null":
            break
        lo += 1
    for n in range(lo, min(lo + 4, hd) + 1):
        check(n)
    k += 1
    if k % 16 == 0:
        head_check()
    if time.time() - said >= 1:
        say()
        said = time.time()
say()

#!/usr/bin/env python3
# tests/node/pipe_devnet/rpc_send.py <port> <txfile> <answers> [per] [conns]:
# every "T <hex>" line of txfile sent as one eth_sendRawTransaction call
# to 127.0.0.1:<port> (the validator's front workers), over conns keep-alive
# connections (default 4) at once, line i on connection (i // per) % conns
# (per: a sender's consecutive transfers, kept in order on one connection);
# then a copy of every 50th line with a signature byte flipped (another
# sender or none: an error answer). Writes "<i> <result or error code and
# message>" per call, in line order, to answers.
import http.client, json, sys, threading

port, src, out = int(sys.argv[1]), sys.argv[2], sys.argv[3]
per = int(sys.argv[4]) if len(sys.argv) > 4 else 1
conns = int(sys.argv[5]) if len(sys.argv) > 5 else 4
txs = [l.split()[1] for l in open(src) if l.startswith("T ")]
bad = []
for i in range(0, len(txs), 50):
    h = txs[i]
    k = len(h) - 4  # inside s, the signature's last field
    bad.append(h[:k] + format(int(h[k:k + 2], 16) ^ 0x5a, "02x") + h[k + 2:])
ans = [None] * (len(txs) + len(bad))


def send(c, i, raw):
    body = json.dumps({"jsonrpc": "2.0", "id": i, "method": "eth_sendRawTransaction", "params": [raw]})
    for _ in range(3):
        try:
            c.request("POST", "/", body, {"content-type": "application/json"})
            r = json.loads(c.getresponse().read())
            break
        except (OSError, http.client.HTTPException):
            c.close()
    else:
        ans[i] = "noanswer"
        return
    if "result" in r:
        ans[i] = r["result"]
    else:
        e = r.get("error") or {}
        ans[i] = "error %s %s" % (e.get("code"), e.get("message", ""))


def run(items):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
    for i, raw in items:
        send(c, i, raw)
    c.close()


def all_at_once(items):
    parts = [[] for _ in range(conns)]
    for i, raw in items:
        parts[(i // per) % conns].append((i, raw))
    th = [threading.Thread(target=run, args=(p,)) for p in parts]
    for t in th:
        t.start()
    for t in th:
        t.join()


all_at_once(list(enumerate(txs)))
all_at_once([(len(txs) + j, raw) for j, raw in enumerate(bad)])
with open(out, "w") as f:
    for i, a in enumerate(ans):
        f.write("%d %s\n" % (i, a))

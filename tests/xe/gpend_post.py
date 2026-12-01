import json, socket, sys
# gpend_post.py <port> <sends> <out>: tests/xe/gpend_send.sh's burst. Over one
# keep-alive HTTP/1.1 connection, pipelined: every line of <sends> ("<set>
# <sender address> <raw>") as an eth_sendRawTransaction, then, as soon as
# all are answered, each set "a" and "g" sender's eth_getTransactionCount at
# "latest" and "pending" and each admitted transaction's
# eth_getTransactionByHash, all at once. Writes <out>: "s <set> <address>
# <result or ERR message>" per send, then "n <set> <address> <latest>
# <pending>" and "t <set> <hash> <address> <answer's hash> <answer's from>
# <its blockNumber>" (lowercase, null when none).
port, sf, of = int(sys.argv[1]), sys.argv[2], sys.argv[3]
sends = [l.split() for l in open(sf) if len(l.split()) == 3]
s = socket.create_connection(('127.0.0.1', port), timeout=60)
s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
buf = [b'']
def req(i, m, p):
    b = json.dumps({'jsonrpc': '2.0', 'id': i, 'method': m, 'params': p}).encode()
    return b'POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n' % len(b) + b
def answers(n):
    out = []
    while len(out) < n:
        b = buf[0]
        he = b.find(b'\r\n\r\n')
        if he >= 0:
            cl = 0
            for h in b[:he].split(b'\r\n')[1:]:
                if h.lower().startswith(b'content-length:'):
                    cl = int(h.split(b':', 1)[1])
            if len(b) >= he + 4 + cl:
                try:
                    out.append(json.loads(b[he + 4:he + 4 + cl]))
                except ValueError:
                    out.append({})
                buf[0] = b[he + 4 + cl:]
                continue
        d = s.recv(1 << 20)
        if not d:
            break
        buf[0] += d
    return out + [{}] * (n - len(out))
s.sendall(b''.join(req(i + 1, 'eth_sendRawTransaction', [x[2]]) for i, x in enumerate(sends)))
sa = answers(len(sends))
rq, kind = [], []
addrs = []
for x in sends:
    if x[0] in ('a', 'g') and (x[0], x[1]) not in addrs:
        addrs.append((x[0], x[1]))
for st, ad in addrs:
    rq.append(req(len(rq) + 1, 'eth_getTransactionCount', [ad, 'latest']))
    rq.append(req(len(rq) + 1, 'eth_getTransactionCount', [ad, 'pending']))
hs = [(x[0], x[1], a.get('result')) for x, a in zip(sends, sa) if isinstance(a.get('result'), str)]
for st, ad, h in hs:
    rq.append(req(len(rq) + 1, 'eth_getTransactionByHash', [h]))
s.sendall(b''.join(rq))
ra = answers(len(rq))
def low(v):
    return v.lower() if isinstance(v, str) else 'null'
with open(of, 'w') as f:
    for x, a in zip(sends, sa):
        r = a.get('result')
        f.write('s %s %s %s\n' % (x[0], x[1], r if isinstance(r, str) else 'ERR ' + str((a.get('error') or {}).get('message', 'no answer'))))
    k = 0
    for st, ad in addrs:
        l, p = ra[k].get('result'), ra[k + 1].get('result')
        f.write('n %s %s %d %d\n' % (st, ad, int(l, 16) if isinstance(l, str) else -1, int(p, 16) if isinstance(p, str) else -1))
        k += 2
    for st, ad, h in hs:
        r = ra[k].get('result') or {}
        f.write('t %s %s %s %s %s %s\n' % (st, h, ad, low(r.get('hash')), low(r.get('from')), low(r.get('blockNumber'))))
        k += 1
s.close()

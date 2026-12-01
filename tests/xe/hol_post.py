import socket, sys, threading, time
# hol_post.py <port> <flood txs> <probe txs> <answers> <flood conns> <probe conns> <flood window> <probe window> [<answer timeout s>]
# Two loads at once, each eth_sendRawTransaction request pipelined over
# keep-alive HTTP/1.1 connections (at most <window> unanswered on each):
#  - flood: lines "<key> <raw>", hot transfers only, on <flood conns>
#    connections, the line on connection <key> % <flood conns>;
#  - probe: lines "<key> <class> <raw>" (class h hot, g general), on
#    <probe conns> connections, the line on connection <key> % <probe conns>
#    in file order (one sender's nonces, keyed by its index, arrive in order).
# Each request's line of <answers>, flood ones first, then probe ones, in
# file order: "<f|p> <class> <sent ms> <answered ms> <body>" (wall-clock ms;
# answered -1 and body {"error":"no answer"} when none came: a connection
# that waits <answer timeout> (300) s for its next answer gives up).
port = int(sys.argv[1])
ff, pf, ansf = sys.argv[2], sys.argv[3], sys.argv[4]
fc, pc, fw, pw = int(sys.argv[5]), int(sys.argv[6]), int(sys.argv[7]), int(sys.argv[8])
tmo = int(sys.argv[9]) if len(sys.argv) > 9 else 300
def load(fn, probe):
    out = []
    for l in open(fn):
        p = l.split()
        if probe and len(p) == 3:
            out.append((int(p[0]), p[1], p[2]))
        elif not probe and len(p) == 2:
            out.append((int(p[0]), 'h', p[1]))
    return out
txs = [('f',) + t for t in load(ff, False)] + [('p',) + t for t in load(pf, True)]
sent = [0.0] * len(txs)
got = [-1.0] * len(txs)
ans = [None] * len(txs)
def req(i):
    b = ('{"jsonrpc":"2.0","id":%d,"method":"eth_sendRawTransaction","params":["%s"]}' % (i + 1, txs[i][3])).encode()
    return b'POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n' % len(b) + b
go = threading.Event()
def run(kind, k, nc, win):
    idx = [i for i in range(len(txs)) if txs[i][0] == kind and txs[i][1] % nc == k]
    if not idx:
        return
    s = socket.create_connection(('127.0.0.1', port), timeout=tmo)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    rq = [req(i) for i in idx]
    go.wait()
    buf = b''; ns = 0; ng = 0
    while ng < len(idx):
        if ns < len(idx) and ns - ng < win:
            n = min(len(idx), ng + win) - ns
            now = time.time() * 1000.0
            for j in range(ns, ns + n):
                sent[idx[j]] = now
            s.sendall(b''.join(rq[ns:ns + n]))
            ns += n
        while True:
            he = buf.find(b'\r\n\r\n')
            if he >= 0:
                cl = 0
                for h in buf[:he].split(b'\r\n')[1:]:
                    if h.lower().startswith(b'content-length:'):
                        cl = int(h.split(b':', 1)[1])
                if len(buf) >= he + 4 + cl:
                    got[idx[ng]] = time.time() * 1000.0
                    ans[idx[ng]] = buf[he + 4:he + 4 + cl].decode(errors='replace').replace('\n', ' ')
                    buf = buf[he + 4 + cl:]; ng += 1
                    continue
            break
        if ng < ns and (ns == len(idx) or ns - ng >= win):
            try:
                d = s.recv(1 << 20)
            except socket.timeout:
                break
            if not d:
                break
            buf += d
    s.close()
ts = [threading.Thread(target=run, args=('f', k, fc, fw)) for k in range(fc)]
ts += [threading.Thread(target=run, args=('p', k, pc, pw)) for k in range(pc)]
for t in ts: t.start()
time.sleep(1.0)
go.set()
for t in ts: t.join()
with open(ansf, 'w') as f:
    for i, t in enumerate(txs):
        f.write('%s %s %.1f %.1f %s\n' % (t[0], t[2], sent[i], got[i], ans[i] if ans[i] is not None else '{"error":"no answer"}'))

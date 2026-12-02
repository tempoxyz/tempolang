import selectors, socket, sys, time, json
# early_post.py <port> <txs file> <conns> <window> <out>: every line of
# <txs file> one eth_sendRawTransaction request, spread over <conns>
# keep-alive HTTP/1.1 connections, each with up to <window> requests in
# flight (pipelined); counts the answers by kind (a hash, "txpool is full",
# other) and writes them with the elapsed time to <out> (JSON); prints one
# line. Every "txpool is full" answer must be the late refusal's bytes
# (xe_in.tl xin_rj_err) for its id.
port, txf, nc, win, out = int(sys.argv[1]), sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
txs = [l.strip() for l in open(txf) if l.strip()]
def req(i, tx):
    b = ('{"jsonrpc":"2.0","id":%d,"method":"eth_sendRawTransaction","params":["%s"]}' % (i + 1, tx)).encode()
    return b'POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n' % len(b) + b
reqs = [req(i, t) for i, t in enumerate(txs)]
per = [list(range(c, len(reqs), nc)) for c in range(nc)]
sel = selectors.DefaultSelector()
st = []
for c in range(nc):
    s = socket.create_connection(('127.0.0.1', port), timeout=60)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    s.setblocking(False)
    st.append({'s': s, 'q': per[c], 'nx': 0, 'got': 0, 'buf': b'', 'out': b''})
    sel.register(s, selectors.EVENT_READ, c)
cnt = {'ok': 0, 'full': 0, 'other': 0}; bad = []; ex = []
def pump(c):
    x = st[c]
    while x['nx'] < len(x['q']) and x['nx'] - x['got'] < win:
        x['out'] += reqs[x['q'][x['nx']]]; x['nx'] += 1
    if x['out']:
        try:
            k = x['s'].send(x['out']); x['out'] = x['out'][k:]
        except BlockingIOError:
            pass
def parse(c):
    x = st[c]; b = x['buf']
    while True:
        he = b.find(b'\r\n\r\n')
        if he < 0: break
        cl = 0
        for h in b[:he].split(b'\r\n')[1:]:
            if h[:15].lower() == b'content-length:': cl = int(h.split(b':', 1)[1])
        if len(b) < he + 4 + cl: break
        body = b[he + 4:he + 4 + cl]; b = b[he + 4 + cl:]
        idx = x['q'][x['got']]; x['got'] += 1
        if b'"result":"0x' in body: cnt['ok'] += 1
        elif b'txpool is full' in body:
            cnt['full'] += 1
            want = b'{"jsonrpc":"2.0","id":%d,"error":{"code":-32003,"message":"txpool is full"}}' % (idx + 1)
            if body != want and len(bad) < 3: bad.append(body[:200].decode('latin1'))
        else:
            cnt['other'] += 1
            if len(ex) < 3: ex.append(body[:200].decode('latin1'))
    x['buf'] = b
t0 = time.time()
for c in range(nc): pump(c)
while sum(x['got'] for x in st) < len(reqs):
    if time.time() - t0 > 600: break
    for key, _ in sel.select(timeout=5):
        c = key.data
        try:
            d = st[c]['s'].recv(1 << 20)
        except BlockingIOError:
            continue
        if not d:
            sel.unregister(st[c]['s']); continue
        st[c]['buf'] += d; parse(c); pump(c)
    for c in range(nc):
        if st[c]['out']: pump(c)
el = time.time() - t0
r = {'sent': len(reqs), 'answered': sum(x['got'] for x in st), 'secs': round(el, 3), 'rate': round(len(reqs) / el), **cnt, 'bad_full': bad, 'other_ex': ex}
json.dump(r, open(out, 'w'))
print('early_post: %d requests over %d connections (window %d) in %.2f s (%d/s): %d admitted, %d txpool is full, %d other%s' % (len(reqs), nc, win, el, r['rate'], cnt['ok'], cnt['full'], cnt['other'], (' FULL ANSWER MISMATCH ' + bad[0]) if bad else ''))

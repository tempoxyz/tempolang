#!/usr/bin/env python3
# xfer.py: copy a directory tree between boxes over TCP, many streams, every chunk sha256-checked on both ends.
#   recv PORT DEST NSTREAMS      (listens; writes files under DEST; prints a manifest of chunk hashes to DEST.recv.sha)
#   send HOST PORT SRC NSTREAMS  (SRC is a directory; sends every regular file in chunks; writes SRC.sent.sha)
import os, sys, socket, struct, hashlib, threading, json, time, stat
CH = 1 << 30
def recvall(s, n):
    b = bytearray(n); v = memoryview(b); i = 0
    while i < n:
        k = s.recv_into(v[i:], n - i)
        if k == 0: raise EOFError
        i += k
    return bytes(b)
def recv(port, dest, n):
    ls = socket.socket(); ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); ls.bind(('0.0.0.0', port)); ls.listen(64)
    out = {}; lock = threading.Lock()
    def worker(c):
        c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 64 << 20)
        while True:
            h = c.recv(4, socket.MSG_WAITALL)
            if len(h) < 4: break
            ln = struct.unpack('!I', h)[0]
            meta = json.loads(recvall(c, ln))
            if meta.get('end'): break
            p = os.path.join(dest, meta['path'])
            if meta.get('dir'): os.makedirs(p, exist_ok=True); continue
            if meta.get('link'):
                os.makedirs(os.path.dirname(p), exist_ok=True)
                try: os.symlink(meta['link'], p)
                except FileExistsError: pass
                continue
            os.makedirs(os.path.dirname(p), exist_ok=True)
            fd = os.open(p, os.O_WRONLY | os.O_CREAT, meta['mode'])
            if meta['off'] == 0: os.ftruncate(fd, meta['size'])
            hs = hashlib.sha256(); left = meta['len']; off = meta['off']; buf = bytearray(8 << 20); mv = memoryview(buf)
            while left:
                k = c.recv_into(mv[:min(left, len(buf))])
                if k == 0: raise EOFError
                os.pwrite(fd, mv[:k], off); hs.update(mv[:k]); off += k; left -= k
            os.close(fd)
            with lock: out['%s@%d' % (meta['path'], meta['off'])] = hs.hexdigest()
        c.close()
    ts = []
    for i in range(n):
        c, _ = ls.accept(); t = threading.Thread(target=worker, args=(c,)); t.start(); ts.append(t)
    for t in ts: t.join()
    json.dump(out, open(dest.rstrip('/') + '.recv.sha', 'w'), indent=0, sort_keys=True)
    print('recv done', len(out), 'chunks')
def send(host, port, src, n):
    items = []
    for root, ds, fs in os.walk(src):
        for d in ds:
            pd = os.path.join(root, d)
            if os.path.islink(pd): items.append(('link', os.path.relpath(pd, src), os.readlink(pd)))
            else: items.append(('dir', os.path.relpath(pd, src), None))
        for f in fs:
            pf = os.path.join(root, f); st = os.lstat(pf)
            if stat.S_ISLNK(st.st_mode): items.append(('link', os.path.relpath(pf, src), os.readlink(pf))); continue
            if not stat.S_ISREG(st.st_mode): continue
            rp = os.path.relpath(pf, src)
            for off in range(0, max(st.st_size, 1), CH):
                items.append(('chunk', rp, (off, min(CH, st.st_size - off), st.st_size, stat.S_IMODE(st.st_mode))))
    pre = [x for x in items if x[0] != 'chunk']; ch = sorted([x for x in items if x[0] == 'chunk'], key=lambda x: -x[2][1])
    q = list(ch); lock = threading.Lock(); out = {}; tot = [0]; t0 = time.time()
    def hdr(s, m):
        b = json.dumps(m).encode(); s.sendall(struct.pack('!I', len(b)) + b)
    def worker(i):
        s = socket.create_connection((host, port)); s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 64 << 20)
        if i == 0:
            for k, p, v in pre: hdr(s, {'path': p, 'dir': k == 'dir', 'link': v if k == 'link' else None})
        while True:
            with lock:
                if not q: break
                _, p, (off, ln, size, mode) = q.pop(0)
            hdr(s, {'path': p, 'off': off, 'len': ln, 'size': size, 'mode': mode})
            fd = os.open(os.path.join(src, p), os.O_RDONLY); hs = hashlib.sha256(); left = ln; o = off
            while left:
                b = os.pread(fd, min(left, 8 << 20), o)
                if not b: raise EOFError(p)
                s.sendall(b); hs.update(b); o += len(b); left -= len(b)
            os.close(fd)
            with lock: out['%s@%d' % (p, off)] = hs.hexdigest(); tot[0] += ln
        hdr(s, {'end': True}); s.close()
    ts = [threading.Thread(target=worker, args=(i,)) for i in range(n)]
    for t in ts: t.start()
    while any(t.is_alive() for t in ts):
        time.sleep(15); print('sent %.1f GB %.0f MB/s' % (tot[0] / 1e9, tot[0] / 1e6 / (time.time() - t0)), flush=True)
    for t in ts: t.join()
    json.dump(out, open(src.rstrip('/') + '.sent.sha', 'w'), indent=0, sort_keys=True)
    print('send done', len(out), 'chunks', round(tot[0] / 1e9, 1), 'GB', round(time.time() - t0), 's')
if sys.argv[1] == 'recv': recv(int(sys.argv[2]), sys.argv[3], int(sys.argv[4]))
else: send(sys.argv[2], int(sys.argv[3]), sys.argv[4], int(sys.argv[5]))

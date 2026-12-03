#!/usr/bin/env python3
# load_qrpc.py: bench send's --query-rpc-url (scripts/storage/load.sh): the
# node's JSON-RPC passed through, except an eth_getBlockByNumber(<n>, false)
# the node answers null for a block its block store holds: the RPC's summary
# ring (src-tl/node/rpc_leaf.tl RSL_CAP, ~30M transactions) drops a long
# phase's first blocks (a 300 s phase at 150k tx/s loses ~330 of 1,400) before
# txgen's report reads them back (bench-core collect_block_stats: "block 12
# not found", the pipeline exits 1 and its report-<phase>.json stays empty).
# That block is answered from the store (<datadir>/**/run/journal.blocks,
# net/bstore.tl records, read as the node appends them) as the node's RPC
# writes a block (src-tl/node/rpc_block.tl rpc_block_json, rpc_leaf.tl
# rpc_head_json): the record's digest as its hash, the Tempo header's
# fields, size, timestampMillis, uncles, each transaction's hash (keccak256
# of its envelope, keccak_many.c) and withdrawals. A record whose digest is
# not its header's keccak is not served (the node's null stands, and the
# pipeline fails as before). A node with no store (reth) is only passed
# through.
# LOAD_QRPC_CHECK=1: every block the node answers is also built from the
# store and the two compared field by field (qrpc_check_* below; the first
# differences go to stderr), the check that the store's answer is the node's.
# <stats>: "<metric> <value>" lines, rewritten as they change and at
# SIGTERM: qrpc_store_blocks (answers from the store), qrpc_store_missing (a
# null for a block the store lacked too), qrpc_store_bad (records that failed
# the digest check or did not decode), qrpc_check_same, qrpc_check_diff,
# qrpc_check_absent (answered by the node, not yet in the store).
#   load_qrpc.py <node rpc url> <listen addr> <port> <datadir> <stats>
import collections, ctypes, glob, json, os, signal, struct, subprocess, sys, tempfile, threading, urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAGIC = 1396855892  # "TLBS"
CACHE_B = 1 << 30   # built answers kept (4 pipelines read the same blocks)


def rlp_item(b, i):
    """(payload start, payload length, is a list) of the RLP item at i"""
    c = b[i]
    if c < 0x80:
        return i, 1, False
    if c < 0xB8:
        return i + 1, c - 0x80, False
    if c < 0xC0:
        n = c - 0xB7
        return i + 1 + n, int.from_bytes(b[i + 1:i + 1 + n], "big"), False
    if c < 0xF8:
        return i + 1, c - 0xC0, True
    n = c - 0xF7
    return i + 1 + n, int.from_bytes(b[i + 1:i + 1 + n], "big"), True


def items(b, s, n):
    """[(item start, payload start, payload length, is a list)] of the list payload b[s:s+n]"""
    out, i = [], s
    while i < s + n:
        ps, pn, lst = rlp_item(b, i)
        if ps + pn > s + n:
            raise ValueError("RLP item past its list")
        out.append((i, ps, pn, lst))
        i = ps + pn
    return out


def keccak_lib(tmp):
    src = os.path.join(os.path.dirname(os.path.abspath(__file__)), "keccak_many.c")
    so = os.path.join(tmp, "keccak_many.so")
    subprocess.run(["cc", "-O2", "-shared", "-fPIC", "-o", so, src], check=True, capture_output=True)
    f = ctypes.CDLL(so).keccak_many
    f.restype = None
    f.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint64, ctypes.c_void_p]

    def many(buf, spans):
        n = len(spans)
        off = (ctypes.c_uint64 * max(n, 1))(*[s for s, _ in spans])
        ln = (ctypes.c_uint64 * max(n, 1))(*[k for _, k in spans])
        out = ctypes.create_string_buffer(32 * max(n, 1))
        f(buf, off, ln, n, out)
        r = out.raw
        return [r[32 * i:32 * i + 32] for i in range(n)]
    if many(b"", [(0, 0)])[0].hex() != "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470":
        raise RuntimeError("keccak_many self-test failed")
    return many


class Store:
    """height -> (digest, block bytes) of the last record of each height in the
    node's journal.blocks (the file, or the first under a datadir), indexed
    as far as whole records reach"""

    def __init__(self, dd):
        self.dd, self.fd, self.off, self.idx, self.lock = dd, None, 0, {}, threading.Lock()

    def get(self, h):
        with self.lock:
            if h not in self.idx:
                if self.fd is None:
                    p = [self.dd] if os.path.isfile(self.dd) else sorted(glob.glob(os.path.join(self.dd, "**", "run", "journal.blocks"), recursive=True))
                    if not p:
                        return None
                    self.fd = os.open(p[0], os.O_RDONLY)
                size = os.fstat(self.fd).st_size
                while self.off + 64 <= size:
                    hd = os.pread(self.fd, 64, self.off)
                    magic, cl, bl, _, ht = struct.unpack_from("<IIIIQ", hd, 0)
                    if magic != MAGIC or self.off + 64 + cl + bl > size:
                        break  # a torn tail: read again once the node has written it
                    self.idx[ht] = (hd[24:56], self.off + 64 + cl, bl)
                    self.off += 64 + cl + bl
            e = self.idx.get(h)
            fd = self.fd
        if e is None:
            return None
        b = os.pread(fd, e[2], e[1])
        return (e[0], b) if len(b) == e[2] else None


# the alloy header's fields as rpc_head_json writes them: s (bytes, hex) or q
# (quantity); the ones past nonce only when the header has them
INNER = [("parentHash", "s"), ("sha3Uncles", "s"), ("miner", "s"), ("stateRoot", "s"), ("transactionsRoot", "s"),
         ("receiptsRoot", "s"), ("logsBloom", "s"), ("difficulty", "q"), ("number", "q"), ("gasLimit", "q"),
         ("gasUsed", "q"), ("timestamp", "q"), ("extraData", "s"), ("mixHash", "s"), ("nonce", "s"),
         ("baseFeePerGas", "q"), ("withdrawalsRoot", "s"), ("blobGasUsed", "q"), ("excessBlobGas", "q"),
         ("parentBeaconBlockRoot", "s"), ("requestsHash", "s"), ("blockAccessListHash", "s")]


def qty(v):
    return "0x%x" % v


def build(dig, blk, km):
    """the node's eth_getBlockByNumber(_, false) object for a stored block, or
    raises ValueError"""
    s, n, lst = rlp_item(blk, 0)
    if not lst or s + n > len(blk):
        raise ValueError("block is not an RLP list")
    top = items(blk, s, n)
    if len(top) < 3 or not (top[0][3] and top[1][3] and top[2][3]):
        raise ValueError("block is not [header, transactions, ommers, ...]")
    th = items(blk, top[0][1], top[0][2])  # Tempo's [general gas, shared gas, millis, header, context]
    if len(th) < 4 or not th[3][3]:
        raise ValueError("Tempo header's fourth item is not a header")

    def pay(it):
        return blk[it[1]:it[1] + it[2]]

    def num(it):
        return int.from_bytes(pay(it), "big")
    ih = items(blk, th[3][1], th[3][2])
    if len(ih) < 15:
        raise ValueError("header has %d fields" % len(ih))
    txs = items(blk, top[1][1], top[1][2])
    # a typed transaction is an RLP string (its envelope, the hashed bytes),
    # a legacy one an RLP list (hashed whole)
    spans = [(it[0], it[1] + it[2] - it[0]) if it[3] else (it[1], it[2]) for it in txs]
    oms = items(blk, top[2][1], top[2][2])
    hs = km(blk, [(th[3][0], th[3][1] + th[3][2] - th[3][0]), (top[0][0], top[0][1] + top[0][2] - top[0][0])] +
            [(it[0], it[1] + it[2] - it[0]) for it in oms] + spans)
    if dig not in (hs[0], hs[1]):
        raise ValueError("digest 0x%s is not the header's keccak" % dig.hex())
    r = collections.OrderedDict()
    r["hash"] = "0x" + dig.hex()
    r["mainBlockGeneralGasLimit"] = qty(num(th[0]))
    r["sharedGasLimit"] = qty(num(th[1]))
    r["timestampMillisPart"] = qty(num(th[2]))
    for k, (name, kind) in enumerate(INNER):
        if k >= len(ih):
            break
        r[name] = "0x" + pay(ih[k]).hex() if kind == "s" else qty(num(ih[k]))
    if len(th) > 4 and th[4][3]:
        c = items(blk, th[4][1], th[4][2])
        if len(c) >= 4:
            r["consensusContext"] = collections.OrderedDict(
                [("epoch", num(c[0])), ("view", num(c[1])), ("parentView", num(c[2])), ("proposer", "0x" + pay(c[3]).hex())])
    r["size"] = qty(len(blk))
    r["timestampMillis"] = qty(num(ih[11]) * 1000 + num(th[2]))
    r["uncles"] = ["0x" + h.hex() for h in hs[2:2 + len(oms)]]
    r["transactions"] = ["0x" + h.hex() for h in hs[2 + len(oms):]]
    if len(top) > 3 and top[3][3]:
        wl = []
        for w in items(blk, top[3][1], top[3][2]):
            f = items(blk, w[1], w[2])
            wl.append(collections.OrderedDict([("index", qty(num(f[0]))), ("validatorIndex", qty(num(f[1]))),
                                               ("address", "0x" + pay(f[2]).hex()), ("amount", qty(num(f[3])))]))
        r["withdrawals"] = wl
    return r


def main(a):
    node, addr, port, dd, stats_path = a[0], a[1], int(a[2]), a[3], a[4]
    check = os.environ.get("LOAD_QRPC_CHECK") == "1"
    km = keccak_lib(tempfile.mkdtemp(prefix="qrpc."))
    store = Store(dd)
    st = collections.OrderedDict((k, 0) for k in ("qrpc_store_blocks", "qrpc_store_missing", "qrpc_store_bad",
                                                   "qrpc_check_same", "qrpc_check_diff", "qrpc_check_absent"))
    slock = threading.Lock()
    cache, cache_b = collections.OrderedDict(), [0]
    said = [0]

    def bump(k):
        with slock:
            st[k] += 1
            tmp = stats_path + ".tmp"
            with open(tmp, "w") as f:
                f.write("".join("%s %d\n" % kv for kv in st.items()))
            os.replace(tmp, stats_path)

    def say(m):
        if said[0] < 8:
            said[0] += 1
            print("qrpc: " + m, file=sys.stderr, flush=True)

    def stored(n):
        """the node's block object for height n from the store, or None"""
        with slock:
            if n in cache:
                cache.move_to_end(n)
                return cache[n]
        rec = store.get(n)
        if rec is None:
            return None
        try:
            obj = build(rec[0], rec[1], km)
        except (IndexError, ValueError) as e:
            say("block %d in the store: %s" % (n, e))
            bump("qrpc_store_bad")
            return None
        js = json.dumps(obj, separators=(",", ":"))
        with slock:
            cache[n] = js
            cache_b[0] += len(js)
            while cache_b[0] > CACHE_B and len(cache) > 1:
                cache_b[0] -= len(cache.popitem(last=False)[1])
        return js

    def forward(body):
        rq = urllib.request.Request(node, body, {"content-type": "application/json"})
        try:
            with urllib.request.urlopen(rq, timeout=300) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    def answer(body):
        code, raw = forward(body)
        try:
            q = json.loads(body)
        except ValueError:
            return code, raw
        if not isinstance(q, dict) or q.get("method") != "eth_getBlockByNumber" or code != 200:
            return code, raw
        p = q.get("params") or []
        if not p or not isinstance(p[0], str) or not p[0].startswith("0x") or (len(p) > 1 and p[1]):
            return code, raw
        n = int(p[0], 16)
        if len(raw) < 512:
            try:
                res = json.loads(raw)
            except ValueError:
                return code, raw
            if not isinstance(res, dict) or "result" not in res or res["result"] is not None:
                return code, raw
            js = stored(n)
            if js is None:
                bump("qrpc_store_missing")
                return code, raw
            bump("qrpc_store_blocks")
            return 200, ('{"jsonrpc":"2.0","id":%s,"result":%s}' % (json.dumps(q.get("id")), js)).encode()
        if check:
            js = stored(n)
            if js is None:
                bump("qrpc_check_absent")
            else:
                mine, theirs = json.loads(js), json.loads(raw).get("result")
                if mine == theirs:
                    bump("qrpc_check_same")
                else:
                    bump("qrpc_check_diff")
                    ks = sorted(set(mine) | set(theirs or {}))
                    say("block %d: store and node differ at %s" % (n, [k for k in ks if (theirs or {}).get(k) != mine.get(k)][:8]))
        return code, raw

    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def do_GET(self):  # load.sh's readiness probe, which reaches no node
            self.send_response(200)
            self.send_header("content-length", "0")
            self.end_headers()

        def do_POST(self):
            body = self.rfile.read(int(self.headers.get("content-length") or 0))
            try:
                code, raw = answer(body)
            except Exception as e:  # the node gone, a timeout: the client sees it fail
                say("%s" % e)
                code, raw = 502, b""
            self.send_response(code)
            self.send_header("content-type", "application/json")
            self.send_header("content-length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

    with slock:
        with open(stats_path, "w") as f:
            f.write("".join("%s %d\n" % kv for kv in st.items()))
    srv = ThreadingHTTPServer((addr, port), H)
    srv.daemon_threads = True
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

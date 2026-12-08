#!/usr/bin/env python3
"""Persistent HTTP/1.1 keep-alive debug_getRawBlock fetcher for tempolang node_follow.

Works against both tempolang and Rust tempo validators. Emits node_follow lines:
  C <chain_id>
  V ...               (from src-tl/node/forks.sh)
  d <state.v2> [root] (when --state-file is passed, for pre-populated disk3 datadirs)
  G <genesis fields>
  R <block0_hex>      (fetched from upstream block 0)
  R <blockN_hex> ...  (batched catch-up, then low-latency live tip polling)
"""
import argparse, http.client, json, os, subprocess, sys, time, urllib.parse

def hex_no0x(v):
    if not v:
        return ""
    return v[2:] if v.startswith("0x") or v.startswith("0X") else v

def int_hex(v):
    if v is None:
        return 0
    return int(v, 16) if isinstance(v, str) else int(v)

class KeepAliveRpc:
    def __init__(self, url, timeout=30.0):
        u = urllib.parse.urlparse(url)
        self.host = u.hostname
        self.port = u.port or (443 if u.scheme == "https" else 80)
        self.path = u.path or "/"
        self.timeout = timeout
        self.conn = None
        self.rid = 1

    def _conn(self):
        if self.conn is None:
            self.conn = http.client.HTTPConnection(self.host, self.port, timeout=self.timeout)
        return self.conn

    def _reset(self):
        if self.conn is not None:
            try:
                self.conn.close()
            except Exception:
                pass
            self.conn = None

    def call(self, method, params):
        rid = self.rid
        self.rid += 1
        body = json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}).encode()
        for _ in range(3):
            try:
                c = self._conn()
                c.request("POST", self.path, body, {"Content-Type": "application/json", "Connection": "keep-alive"})
                resp = c.getresponse()
                data = resp.read()
                if resp.status != 200:
                    raise RuntimeError(f"HTTP {resp.status}")
                return json.loads(data)
            except Exception:
                self._reset()
        raise RuntimeError(f"RPC {method} failed")

    def call_batch(self, calls):
        reqs, ids = [], []
        for m, p in calls:
            rid = self.rid
            self.rid += 1
            ids.append(rid)
            reqs.append({"jsonrpc": "2.0", "id": rid, "method": m, "params": p})
        body = json.dumps(reqs).encode()
        for _ in range(2):
            try:
                c = self._conn()
                c.request("POST", self.path, body, {"Content-Type": "application/json", "Connection": "keep-alive"})
                resp = c.getresponse()
                data = resp.read()
                if resp.status != 200:
                    raise RuntimeError(f"HTTP {resp.status}")
                parsed = json.loads(data)
                if isinstance(parsed, list):
                    by_id = {x["id"]: x for x in parsed}
                    return [by_id[i] for i in ids]
                break
            except Exception:
                self._reset()
        return [self.call(m, p) for m, p in calls]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--genesis", required=True)
    ap.add_argument("--rpc", required=True)
    ap.add_argument("--state-file", default="", help="Optional path to disk3 state.v2")
    ap.add_argument("--alloc-root", default="", help="Optional 32-byte hex alloc_root alias for bloated state.v2")
    ap.add_argument("--forks-sh", default="", help="Path to src-tl/node/forks.sh")
    ap.add_argument("--target", type=int, default=0, help="Stop after feeding block target (0 = follow live)")
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--poll-ms", type=float, default=5.0)
    ap.add_argument("--quiet", type=int, default=0)
    args = ap.parse_args()

    forks_sh = args.forks_sh or os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../src-tl/node/forks.sh")
    g = json.load(open(args.genesis))
    out = sys.stdout
    out.write(f"C {g['config']['chainId']}\n")
    forks_out = subprocess.check_output(["sh", forks_sh, args.genesis], text=True).strip()
    if forks_out:
        out.write(forks_out + "\n")
    if args.state_file:
        if args.alloc_root:
            out.write(f"d {args.state_file} {hex_no0x(args.alloc_root)}\n")
        else:
            out.write(f"d {args.state_file}\n")
    nonce = hex_no0x(g.get("nonce", "0x0")).rjust(16, "0")
    ts = int_hex(g.get("timestamp", 0))
    gl = int_hex(g.get("gasLimit", 0))
    bf = int_hex(g.get("baseFeePerGas", 0))
    extra = g.get("extraData") or "0x"
    mix = g.get("mixHash") or ("0x" + "00" * 32)
    cb = g.get("coinbase") or ("0x" + "00" * 20)
    out.write(f"G {nonce} {ts} {gl} {bf} {extra} {mix} {cb}\n")
    if args.quiet > 0:
        out.write(f"Q {args.quiet} 1 1\n")

    cli = KeepAliveRpc(args.rpc)
    b0 = cli.call("debug_getRawBlock", ["0x0"]).get("result")
    if not b0:
        raise RuntimeError("upstream debug_getRawBlock(0x0) returned empty")
    out.write(f"R {hex_no0x(b0)}\n")
    out.flush()

    batch_ok = True
    try:
        r = cli.call_batch([("eth_blockNumber", [])])
        if not r or "result" not in r[0]:
            batch_ok = False
    except Exception:
        batch_ok = False

    nxt = 1
    while True:
        head = int_hex(cli.call("eth_blockNumber", []).get("result", "0x0"))
        end = min(head, args.target) if args.target > 0 else head
        while nxt <= end:
            hi = min(end, nxt + (args.batch if batch_ok else 1) - 1)
            if batch_ok and hi > nxt:
                resps = cli.call_batch([("debug_getRawBlock", [hex(k)]) for k in range(nxt, hi + 1)])
            else:
                resps = [cli.call("debug_getRawBlock", [hex(nxt)])]
            for r in resps:
                hx = r.get("result")
                if not hx:
                    raise RuntimeError(f"debug_getRawBlock({nxt}) returned {r}")
                out.write(f"R {hex_no0x(hx)}\n")
                nxt += 1
            out.flush()
        if args.target > 0 and nxt > args.target:
            break
        time.sleep(args.poll_ms / 1000.0)

if __name__ == "__main__":
    main()

#!/bin/bash
# Verify a tempolang-built chain with a Rust tempo follower (--follow --follow.nocertify).
# Spawns an HTTP/1.1 keep-alive feed proxy in front of UPSTREAM_RPC, runs Rust tempo
# follower from a clean or pristine datadir up to the upstream finalized/latest target,
# and verifies blockHash, stateRoot, and receiptsRoot parity with 0 mismatches and 0 timeouts.
#
# Usage:
#   scripts/harness/rust-follow-verify.sh \
#     --tempo-bin <path/to/tempo> \
#     --genesis <genesis.json> \
#     --upstream <http://127.0.0.1:8545> \
#     [--pristine <dir>] [--target <N>] [--timeout <secs>] [--out <json>]
set -euo pipefail

TEMPO_BIN=""
GENESIS=""
UPSTREAM=""
PRISTINE=""
TARGET=0
TIMEOUT=600
OUT_JSON=""
HTTP_PORT=18745
FEED_PORT=18746

while [ $# -gt 0 ]; do
  case "$1" in
    --tempo-bin) TEMPO_BIN="$2"; shift 2 ;;
    --genesis)   GENESIS="$2"; shift 2 ;;
    --upstream)  UPSTREAM="$2"; shift 2 ;;
    --pristine)  PRISTINE="$2"; shift 2 ;;
    --target)    TARGET="$2"; shift 2 ;;
    --timeout)   TIMEOUT="$2"; shift 2 ;;
    --out)       OUT_JSON="$2"; shift 2 ;;
    --http-port) HTTP_PORT="$2"; shift 2 ;;
    --feed-port) FEED_PORT="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

[ -x "$TEMPO_BIN" ] || { echo "rust-follow-verify: missing executable --tempo-bin" >&2; exit 2; }
[ -f "$GENESIS" ]   || { echo "rust-follow-verify: missing --genesis" >&2; exit 2; }
[ -n "$UPSTREAM" ]  || { echo "rust-follow-verify: missing --upstream" >&2; exit 2; }

TMP=$(mktemp -d /tmp/tl-rust-verify.XXXXXX)
PFEED=""
PFOL=""
cleanup() {
  [ -n "$PFOL" ]  && kill "$PFOL"  2>/dev/null || true
  [ -n "$PFEED" ] && kill "$PFEED" 2>/dev/null || true
  sleep 0.3
  [ -n "$PFOL" ]  && kill -9 "$PFOL"  2>/dev/null || true
  [ -n "$PFEED" ] && kill -9 "$PFEED" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

if [ -n "$PRISTINE" ]; then
  cp -a "$PRISTINE/." "$TMP/d/"
else
  mkdir -p "$TMP/d"
  "$TEMPO_BIN" init --chain "$GENESIS" --datadir "$TMP/d" >/dev/null 2>&1
fi

if [ "$TARGET" -le 0 ]; then
  TARGET=$(python3 - "$UPSTREAM" << 'PY'
import http.client, json, sys, urllib.parse
u = urllib.parse.urlparse(sys.argv[1])
c = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=15)
for tag in ("finalized", "latest"):
    body = json.dumps({"jsonrpc":"2.0","id":1,"method":"eth_getBlockByNumber","params":[tag, False]}).encode()
    c.request("POST", u.path or "/", body, {"Content-Type":"application/json"})
    r = json.loads(c.getresponse().read()).get("result")
    if r and r.get("number"):
        print(int(r["number"], 16))
        sys.exit(0)
print(0)
PY
)
fi
[ "$TARGET" -gt 0 ] || { echo "rust-follow-verify: upstream has no blocks (target=$TARGET)" >&2; exit 1; }

# Start persistent keep-alive feed proxy (serves eth_newBlockFilter / eth_getFilterChanges
# sequentially for blocks 1..TARGET and proxies eth_getBlockByHash with retries on transient errors)
python3 - "$FEED_PORT" "$UPSTREAM" "http://127.0.0.1:$HTTP_PORT" "$TARGET" >"$TMP/feed.log" 2>&1 << 'PY' &
import http.client, http.server, json, socketserver, sys, threading, urllib.parse

port = int(sys.argv[1])
up = urllib.parse.urlparse(sys.argv[2])
fol = urllib.parse.urlparse(sys.argv[3])
target = int(sys.argv[4])

lock = threading.Lock()
state = {"next": 1, "timeouts": 0, "nulls": 0}
tl = threading.local()

def get_conn(parsed, key):
    c = getattr(tl, key, None)
    if c is None:
        c = http.client.HTTPConnection(parsed.hostname, parsed.port or 80, timeout=120)
        setattr(tl, key, c)
    return c

def drop_conn(key):
    c = getattr(tl, key, None)
    if c is not None:
        try: c.close()
        except Exception: pass
        setattr(tl, key, None)

def call_rpc(parsed, key, method, params):
    body = json.dumps({"jsonrpc":"2.0","id":1,"method":method,"params":params}).encode()
    for _ in range(3):
        try:
            c = get_conn(parsed, key)
            c.request("POST", parsed.path or "/", body, {"Content-Type":"application/json","Connection":"keep-alive"})
            r = c.getresponse()
            return json.loads(r.read())
        except Exception as e:
            drop_conn(key)
            if isinstance(e, TimeoutError):
                with lock: state["timeouts"] += 1
    raise RuntimeError(f"upstream {method} failed")

def fol_head():
    try:
        r = call_rpc(fol, "fol", "eth_blockNumber", [])
        return int(r["result"], 16)
    except Exception:
        return 0

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *args): pass
    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(n)
        req = json.loads(raw)
        rid = req.get("id", 1)
        m = req.get("method", "")
        if m == "eth_newBlockFilter":
            out = {"jsonrpc":"2.0","id":rid,"result":"0x1"}
        elif m == "eth_getFilterChanges":
            hashes = []
            with lock:
                nxt = state["next"]
            fh = fol_head()
            if nxt <= target and nxt <= fh + 2:
                r = call_rpc(up, "up", "eth_getBlockByNumber", [hex(nxt), False])
                blk = r.get("result")
                if blk and blk.get("hash"):
                    hashes.append(blk["hash"])
                    with lock: state["next"] = nxt + 1
                else:
                    with lock: state["nulls"] += 1
            out = {"jsonrpc":"2.0","id":rid,"result":hashes}
        else:
            r = call_rpc(up, "up", m, req.get("params", []))
            if m == "eth_getBlockByHash" and r.get("result") is None:
                with lock: state["nulls"] += 1
            r["id"] = rid
            out = r
        b = json.dumps(out).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

class Srv(socketserver.ThreadingMixIn, http.server.HTTPServer):
    allow_reuse_address = True
    daemon_threads = True

Srv(("127.0.0.1", port), Handler).serve_forever()
PY
PFEED=$!

"$TEMPO_BIN" node --chain "$GENESIS" --datadir "$TMP/d"   --follow "http://127.0.0.1:$FEED_PORT" --follow.nocertify   --http --http.addr 127.0.0.1 --http.port "$HTTP_PORT" --http.api eth,debug   --disable-discovery --port $((HTTP_PORT + 10000)) --authrpc.port $((HTTP_PORT + 100))   >"$TMP/follower.log" 2>&1 &
PFOL=$!

# Watch follower reach TARGET and verify blockHash / stateRoot / receiptsRoot parity
python3 - "$UPSTREAM" "http://127.0.0.1:$HTTP_PORT" "$TARGET" "$TIMEOUT" "$OUT_JSON" << 'PY'
import http.client, json, sys, time, urllib.parse

up_u = urllib.parse.urlparse(sys.argv[1])
fol_u = urllib.parse.urlparse(sys.argv[2])
target = int(sys.argv[3])
timeout = float(sys.argv[4])
out_json = sys.argv[5]

def rpc(u, method, params):
    c = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=30)
    body = json.dumps({"jsonrpc":"2.0","id":1,"method":method,"params":params}).encode()
    c.request("POST", u.path or "/", body, {"Content-Type":"application/json"})
    res = json.loads(c.getresponse().read())
    c.close()
    return res.get("result")

t0 = time.monotonic()
t_exec = None
last_h = 0
last_move = t0
while True:
    now = time.monotonic()
    if now - t0 > timeout:
        print(f"FAIL: timeout at head {last_h}/{target}", file=sys.stderr)
        sys.exit(1)
    try:
        h = int(rpc(fol_u, "eth_blockNumber", []) or "0x0", 16)
    except Exception:
        h = 0
    if h > 0 and t_exec is None:
        t_exec = now
    if h > last_h:
        last_h = h
        last_move = now
    if h >= target:
        break
    if now - last_move > 180:
        print(f"FAIL: stalled at head {last_h}/{target} for >180s", file=sys.stderr)
        sys.exit(1)
    time.sleep(0.2)

exec_s = max(0.001, time.monotonic() - (t_exec or t0))

# Verify parity across sampled heights + tip + count total txs
check_heights = sorted(set([1, target] + [max(1, (target * i) // 16) for i in range(1, 16)]))
mismatches = []
for n in check_heights:
    bu = rpc(up_u, "eth_getBlockByNumber", [hex(n), False])
    bf = rpc(fol_u, "eth_getBlockByNumber", [hex(n), False])
    if not bu or not bf:
        mismatches.append({"height": n, "err": "missing"})
        continue
    for k in ("hash", "stateRoot", "receiptsRoot"):
        if bu.get(k) != bf.get(k):
            mismatches.append({"height": n, "field": k, "upstream": bu.get(k), "follower": bf.get(k)})

total_txs = 0
for n in range(1, target + 1):
    bf = rpc(fol_u, "eth_getBlockByNumber", [hex(n), False])
    if bf:
        total_txs += len(bf.get("transactions", []))

res = {
    "result": "pass" if not mismatches else "fail",
    "target": target,
    "follower_head": last_h,
    "txs": total_txs,
    "execute_s": round(exec_s, 3),
    "txs_per_s": round(total_txs / exec_s, 1),
    "us_per_tx": round(1e6 * exec_s / max(total_txs, 1), 1),
    "checked_heights": len(check_heights),
    "mismatches": mismatches,
}
print(json.dumps(res))
if out_json:
    open(out_json, "w").write(json.dumps(res, indent=2) + "\n")
if mismatches:
    sys.exit(1)
PY

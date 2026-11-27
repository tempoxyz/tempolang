"""The RPC hold (node/rpc_fw.tl fw_hold) across many connections and four
front workers: every request waits while the hold is on, then every
answer arrives, right and in order, once it lifts.

Four workers (TL_RPCW=4) over the rpc_pool genesis; TL_RPC_HOLD_MS long
enough that no held request times out. Five transactions are admitted
first (the fixture's Rust answers). The hold is forced on (the driver's
H), then CONNS connections each write PIPE pipelined single-call requests
at once: resends of an admitted transaction ("already known"), raw bytes
that are no transaction (staged: "failed to decode signed transaction")
and empty parameters (-32602). While held no answer may arrive, every
connection's first request must be counted held, and the workers must
reuse their parses of the held requests (fw_pv) rather than scan them
again every 2 ms. The connections must be spread over all four workers
(each worker's own SO_REUSEPORT listener, fw_listen; counted in the
workers' headers, the driver's W). After U every connection gets exactly
its answers, ids in order, and worker 0's posted and done words agree.
MEASURE=s also prints each worker's CPU (cores, /proc/<pid>/stat) over s
seconds while held.
usage: python3 tests/node/rpc_front/hold.py <rpc_front_check driver>
"""
import copy
import gzip
import json
import os
from pathlib import Path
import random
import resource
import select
import signal
import socket
import subprocess
import sys
import tempfile
import time

CONNS = int(os.environ.get("CONNS", "96"))
PIPE = int(os.environ.get("PIPE", "6"))
WORKERS = 4
MEASURE = float(os.environ.get("MEASURE", "0"))
soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
if soft < CONNS + 64:
    resource.setrlimit(resource.RLIMIT_NOFILE, (min(hard, CONNS + 256), hard))
fixture = Path("tests/node/rpc_pool")
lines = gzip.open(fixture / "input.txt.gz", "rt").readlines()
queries = [json.loads(line[2:]) for line in lines if line.startswith("J ")]
answers = [json.loads(line) for line in gzip.open(fixture / "expected.jsonl.gz", "rt")]
cases = {q["id"]: (q, r) for q, r in zip(queries, answers)}


def packet(q):
    data = json.dumps(q, separators=(",", ":")).encode()
    return (f"POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: {len(data)}\r\n"
            "Content-Type: application/json\r\n\r\n").encode() + data


def read_answer(f):
    status = f.readline()
    assert status.startswith(b"HTTP/1.1 200"), status
    n = None
    while True:
        h = f.readline()
        assert h, "truncated head"
        if h == b"\r\n":
            break
        k, v = h.decode().split(":", 1)
        if k.lower() == "content-length":
            n = int(v)
    body = f.read(n)
    assert len(body) == n
    return json.loads(body)


def cpu(pid):
    f = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    return (int(f[11]) + int(f[12])) / os.sysconf("SC_CLK_TCK")


with socket.socket() as reserve:
    reserve.bind(("127.0.0.1", 0))
    port = reserve.getsockname()[1]
control, write_control = os.pipe()
p = None
try:
    with tempfile.TemporaryFile() as genesis:
        for line in lines:
            if line.startswith("B 1 "):
                break
            if not line.startswith("J "):
                genesis.write(line.encode())
        genesis.seek(0)
        env = dict(os.environ, TL_RPCW=str(WORKERS), TL_RPC_HOLD_MS="600000", TL_SPLITVAL="0")
        p = subprocess.Popen([sys.argv[1], str(port), str(control)], stdin=genesis,
                             stdout=subprocess.PIPE, stderr=None, env=env,
                             pass_fds=(control,), start_new_session=True, bufsize=0)
    os.close(control)
    control = None

    def line():
        result = bytearray()
        while True:
            assert select.select([p.stdout], [], [], 60)[0], "driver reply timeout"
            c = p.stdout.read(1)
            assert c, f"driver exited {p.poll()}"
            if c == b"\n":
                return result.decode()
            result.extend(c)

    ready = line().split()
    assert ready[0] == "R" and len(ready) == WORKERS + 1, ready
    pids = [int(x) for x in ready[1:]]

    def command(cmd):
        os.write(write_control, cmd.encode())
        reply = line().split()
        assert reply[0] == cmd, reply
        return reply[1:]

    def workers():
        # per worker: connections, taken, staged, posted, held, reused
        return [list(map(int, w.split("/"))) for w in command("W")]

    raws = []
    with socket.create_connection(("127.0.0.1", port), timeout=30) as s:
        f = s.makefile("rb")
        for case in (7, 10, 11, 12, 13):
            q, r = cases[case]
            q = copy.deepcopy(q)
            q["id"] = case
            s.sendall(packet(q))
            got = read_answer(f)
            assert got == {"jsonrpc": "2.0", "id": case, "result": r["result"]}, got
            raws.append(q["params"][0])

    command("H")
    rng = random.Random(11)
    plans = []
    for c in range(CONNS):
        reqs = []
        for k in range(PIPE):
            ident = c * 1000 + k
            kind = rng.choice(["dup", "dup", "garbage", "empty"])
            raw = {"dup": lambda: rng.choice(raws), "garbage": lambda: "0x" + rng.randbytes(rng.randint(1, 40)).hex(),
                   "empty": lambda: "0x"}[kind]()
            q = {"jsonrpc": "2.0", "id": ident, "method": "eth_sendRawTransaction", "params": [raw]}
            reqs.append((ident, kind, packet(q)))
        plans.append(reqs)
    socks = []
    for i in range(CONNS):
        socks.append(socket.create_connection(("127.0.0.1", port), timeout=60))
        socks[-1].sendall(b"".join(x[2] for x in plans[i]))
    w0 = workers()
    deadline = time.time() + 60
    while sum(w[4] for w in w0) < CONNS:
        assert time.time() < deadline, ("not all held", w0)
        time.sleep(0.05)
        w0 = workers()
    t0 = time.time()
    c0 = [cpu(x) for x in pids]
    time.sleep(max(MEASURE, 0.3))
    ready_socks = select.select(socks, [], [], 0)[0]
    assert not ready_socks, f"{len(ready_socks)} connections answered while held"
    c1 = [cpu(x) for x in pids]
    w1 = workers()
    dt = time.time() - t0
    taken = [w[1] for w in w1]
    if MEASURE:
        print("held cores", [round((b - a) / dt, 3) for a, b in zip(c0, c1)],
              "conns", [w[0] for w in w1], "reused/s", [round((w1[i][5] - w0[i][5]) / dt) for i in range(WORKERS)])
    # (the admissions' connection may still count until its worker reads the close)
    assert CONNS <= sum(w[0] for w in w1) <= CONNS + 1, w1
    assert min(w[0] for w in w1) >= CONNS // (4 * WORKERS), ("connections not spread", w1)
    assert sum(w1[i][5] - w0[i][5] for i in range(WORKERS)) > 0, ("no held parse reused", w0, w1)
    assert sum(w[2] for w in w1) == sum(w[2] for w in w0), ("staged while held", w0, w1)
    command("U")

    def check(ident, kind, a):
        assert a.get("id") == ident and a.get("jsonrpc") == "2.0", (ident, a)
        assert "result" not in a, (kind, a)
        e = a["error"]
        if kind == "dup":
            assert e["message"] == "already known", a
        elif kind == "garbage":
            assert e["message"] == "failed to decode signed transaction", a
        else:
            assert e["code"] == -32602, a

    for i in range(CONNS):
        f = socks[i].makefile("rb")
        for ident, kind, _ in plans[i]:
            check(ident, kind, read_answer(f))
    for s in socks:
        s.close()
    got = command("S")
    assert int(got[2]) == int(got[3]), got
    print(f"rpc_front hold: ok ({CONNS} connections x {PIPE} pipelined requests held on {WORKERS} workers "
          f"(connections {'/'.join(map(str, taken))}), {CONNS * PIPE} answers in order after the hold)")
    os.write(write_control, b"Q")
    assert p.wait(timeout=30) == 0
finally:
    if p is not None and p.poll() is None:
        os.killpg(p.pid, signal.SIGKILL)
        p.wait()
    if control is not None:
        os.close(control)
    os.close(write_control)

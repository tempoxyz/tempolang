"""The RPC hold (node/val_rpc.tl vr_hold_tick, node/vr_hold.tl vrh_want,
node/rpc_fw.tl fw_hold) through the production HTTP/front/ring/admission
path: run 1 fills the mempool past TL_RPC_HOLD with real admissions, the
hold's own step sets the front workers' hold word, a send waits, the
mempool drains (entries dropped as a block's inclusion drops them) and the
hold releases below three quarters of TL_RPC_HOLD, not before; the held
send is then admitted with its own hash and later sends flow. Run 2 keeps
the hold on past TL_RPC_HOLD_MS: every held request is answered "txpool is
full", each within TL_RPC_HOLD_MS of its arrival, the pipelined ones on one
connection too (a request behind a held one is not held its own
TL_RPC_HOLD_MS again), then the hold releases and a send is admitted."""
import copy
import gzip
import json
import os
from pathlib import Path
import select
import signal
import socket
import subprocess
import sys
import tempfile
import time

fixture = Path("tests/node/rpc_pool")
lines = gzip.open(fixture / "input.txt.gz", "rt").readlines()
queries = [json.loads(line[2:]) for line in lines if line.startswith("J ")]
answers = [json.loads(line) for line in gzip.open(fixture / "expected.jsonl.gz", "rt")]
assert len(queries) == len(answers)
cases = {q["id"]: (q, r) for q, r in zip(queries, answers)}


def tx(case):
    q, expected = cases[case]
    q = copy.deepcopy(q)
    assert isinstance(expected.get("result"), str), expected
    return q, expected["result"]


def packet(q):
    data = json.dumps(q, separators=(",", ":")).encode()
    return (f"POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: {len(data)}\r\n"
            "Content-Type: application/json\r\nConnection: keep-alive\r\n\r\n").encode() + data


class Conn:
    # its own buffer: answers that arrive in one segment are all here, so
    # ready() sees the second one (select on the socket would not)
    def __init__(self, port):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=30)
        self.buf = b""

    def fill(self):
        d = self.sock.recv(65536)
        assert d, "connection closed"
        self.buf += d

    def ready(self, s):
        # True when an answer's first bytes are here within s seconds
        if self.buf:
            return True
        if not select.select([self.sock], [], [], s)[0]:
            return False
        self.fill()
        return True

    def receive(self):
        while b"\r\n\r\n" not in self.buf:
            self.fill()
        while True:
            head, rest = self.buf.split(b"\r\n\r\n", 1)
            lines = head.split(b"\r\n")
            assert lines[0].startswith(b"HTTP/1.1 200"), lines[0]
            n = None
            for h in lines[1:]:
                k, v = h.decode().split(":", 1)
                if k.lower() == "content-length":
                    n = int(v)
            assert n is not None, head
            if len(rest) >= n:
                break
            self.fill()
        self.buf = rest[n:]
        return json.loads(rest[:n])

    def close(self):
        self.sock.close()


def run(hold, hold_ms, body):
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
            env = dict(os.environ, TL_RPCW="1", TL_SPLITVAL="0", TL_RPC_HOLD=str(hold), TL_RPC_HOLD_MS=str(hold_ms))
            p = subprocess.Popen([sys.argv[1], str(port), str(control)], stdin=genesis,
                                 stdout=subprocess.PIPE, stderr=None, env=env,
                                 pass_fds=(control,), start_new_session=True, bufsize=0)
        os.close(control)
        control = None

        def line():
            result = bytearray()
            while True:
                assert select.select([p.stdout], [], [], 15)[0], "driver reply timeout"
                c = p.stdout.read(1)
                assert c, f"driver exited {p.poll()}: {result!r}"
                if c == b"\n":
                    return result.decode()
                result.extend(c)

        ready = line().split()
        assert ready[0] == "R" and len(ready) == 2, ready

        def command(cmd):
            os.write(write_control, cmd.encode())
            reply = line().split()
            assert reply[0] == cmd, reply
            return list(map(int, reply[1:]))

        body(port, command)
        os.write(write_control, b"Q")
        assert p.wait(timeout=15) == 0
    finally:
        if p is not None and p.poll() is None:
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()
        if control is not None:
            os.close(control)
        os.close(write_control)


def admitted(a, h):
    assert a.get("result") == h, (a, h)


def full(a):
    assert "result" not in a and a["error"]["code"] == -32003 and a["error"]["message"] == "txpool is full", a


def release(port, command):
    # TL_RPC_HOLD=4: four admitted, the waiting count 4, the hold on
    a = Conn(port)
    for case in (7, 10, 11, 12):
        q, h = tx(case)
        a.sock.sendall(packet(q))
        admitted(a.receive(), h)
    got = command("T")
    assert got == [1, 1, 4], got
    print("hold: filled past TL_RPC_HOLD=4:", got, flush=True)
    b = Conn(port)
    q, h13 = tx(13)
    t0 = time.monotonic()
    b.sock.sendall(packet(q))
    assert not b.ready(1.0), "a send was answered while the hold was on"
    # hysteresis: 3 live is not below 3n/4 = 3, the hold stays
    assert command("D") == [3]
    got = command("T")
    assert got == [1, 1, 3], got
    assert not b.ready(0.5), "a send was answered while the hold was on"
    # 2 live: below 3, released, the hold word 0
    assert command("D") == [2]
    got = command("T")
    assert got == [0, 0, 2], got
    print("hold: drained below 3n/4, released:", got, flush=True)
    assert b.ready(5), "the held send was not answered after the release"
    admitted(b.receive(), h13)
    print(f"hold: the held send admitted after the release ({time.monotonic() - t0:.2f} s)", flush=True)
    q, h21 = tx(21)
    t1 = time.monotonic()
    b.sock.sendall(packet(q))
    admitted(b.receive(), h21)
    print(f"hold: the next send flowed ({time.monotonic() - t1:.3f} s)", flush=True)
    a.close()
    b.close()


def bound(port, command, ms):
    a = Conn(port)
    q, h = tx(7)
    a.sock.sendall(packet(q))
    admitted(a.receive(), h)
    got = command("T")
    assert got == [1, 1, 1], got
    # three requests pipelined on one connection, one write
    b = Conn(port)
    qs = [tx(c)[0] for c in (10, 11, 12)]
    for i, q in enumerate(qs):
        q["id"] = 900 + i
    t0 = time.monotonic()
    b.sock.sendall(b"".join(packet(q) for q in qs))
    took = []
    for i in range(3):
        assert b.ready(ms / 1000 * 4 + 10), f"pipelined request {i} never answered"
        r = b.receive()
        took.append(time.monotonic() - t0)
        assert r.get("id") == 900 + i, r
        full(r)
    print("bound: pipelined answers after", " ".join(f"{t:.2f}" for t in took), "s (TL_RPC_HOLD_MS", ms, ")", flush=True)
    for i, t in enumerate(took):
        assert t < ms / 1000 + 1.0, f"pipelined request {i} held {t:.2f} s, past TL_RPC_HOLD_MS={ms}"
    # released: a send is admitted
    assert command("D") == [0]
    got = command("T")
    assert got == [0, 0, 0], got
    q, h10 = tx(10)
    b.sock.sendall(packet(q))
    admitted(b.receive(), h10)
    print("bound: released, the next send admitted", flush=True)
    a.close()
    b.close()


run(4, 60000, release)
run(1, 1500, lambda port, command: bound(port, command, 1500))
print("rpc_front hold: ok (fill, hold, hysteresis, release, held send admitted, bound per request, every held request answered)")


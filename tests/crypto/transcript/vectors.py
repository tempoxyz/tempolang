# Transcript vectors for drivers/transcript.tl, from a Python port of
# commonware-cryptography's Transcript (cryptography/src/transcript.rs at
# commonwarexyz/monorepo v2026.10.0) over the 'blake3' package. Before
# writing anything it asserts every equality and inequality the Rust unit
# tests and doc tests state, so a port that drifts from transcript.rs fails
# here. usage:
#   vectors.py fixed OUT              the Rust tests' scenarios and the SAKE /
#                                     CUPS key schedules as scripts
#   vectors.py random OUT COUNT SEED  random scripts; OUT.0, OUT.1, ... each
#                                     under the driver's 1 MiB of stdin
import random, sys
import blake3

def leb(v):
    out = bytearray()
    while v >= 128:
        out.append((v & 127) | 128)
        v >>= 7
    out.append(v)
    return bytes(out)

class T:
    """transcript.rs: start(tag, summary) keys BLAKE3 by the summary and
    hashes the one-byte tag; packets end with the LEB128 length (V0) or
    its byte reversal (V1)."""
    NEW, RESUME, FORK, NOISE = 0, 1, 2, 3
    def __init__(s, tag, summary, ver):
        s.h = blake3.blake3(key=summary) if summary is not None else blake3.blake3()
        s.h.update(bytes([tag]))
        s.p, s.v = 0, ver
    def frame(s, p):
        b = leb(p)
        return b[::-1] if s.v == 1 else b
    @staticmethod
    def new(ns, ver):
        t = T(T.NEW, None, ver)
        return t.commit(ns)
    @staticmethod
    def resume(summary, ver):
        return T(T.RESUME, summary, ver)
    def append(s, d):
        s.h.update(d)
        s.p += len(d)
        assert s.p < 1 << 64
        return s
    def commit(s, d):
        s.append(d)
        s.h.update(s.frame(s.p))
        s.p = 0
        return s
    def summarize(s):
        if s.p:
            h = s.h.copy()
            h.update(s.frame(s.p))
            return h.digest()
        return s.h.digest()
    def fork(s, label):
        return T(T.FORK, s.summarize(), s.v).commit(label)
    def noise(s, label, n, seek=0):
        t = T(T.NOISE, s.summarize(), s.v).commit(label)
        return t.h.digest(length=n, seek=seek)

def selfcheck():
    v0 = lambda ns: T.new(ns, 0)
    v1 = lambda ns: T.new(ns, 1)
    assert T.new(b'n1', 1).commit(b'A').summarize() != T.new(b'n2', 1).commit(b'A').summarize()
    s1 = T.new(b'test', 1).commit(b'A').summarize()
    assert s1 != T.resume(s1, 1).summarize()
    assert T.new(b'test', 1).commit(b'A').commit(b'B').summarize() != T.new(b'test', 1).commit(b'AB').summarize()
    assert T.new(b'test', 1).summarize() != T.new(b'testt', 1).commit(b'').summarize()
    assert T.new(b'test', 1).append(b'A').commit(b'B').summarize() == T.new(b'test', 1).commit(b'AB').summarize()
    t = T.new(b'test', 1)
    assert t.summarize() != t.fork(b'A').summarize() and t.fork(b'A').summarize() != t.fork(b'B').summarize()
    assert v0(b'Test-A').summarize() != v0(b'Test-').commit(b'').summarize()
    z = bytes(127)
    split0 = v0(b'').commit(z).commit(b'\x80').summarize()
    merged0 = v0(b'').commit(z + b'\x7f').summarize()
    assert split0 == merged0, 'V0 collision of transcript.rs docs'
    assert v1(b'').commit(z).commit(b'\x80').summarize() != v1(b'').commit(z + b'\x7f').summarize()
    a, b = v0(b'test'), v1(b'test')
    assert a.summarize() == b.summarize() and a.fork(b'fork').summarize() == b.fork(b'fork').summarize()
    assert T.resume(a.summarize(), 0).commit(b'x').summarize() == T.resume(a.summarize(), 1).commit(b'x').summarize()
    assert a.noise(b'noise', 32) == b.noise(b'noise', 32)
    assert a.fork(bytes(128)).summarize() != b.fork(bytes(128)).summarize()
    assert a.noise(bytes(128), 32) != b.noise(bytes(128), 32)
    assert leb((1 << 64) - 1) == bytes([255] * 9 + [1])
    assert v0(b'foo').append(b'AB').summarize() == v0(b'foo').append(b'A').commit(b'B').summarize()
    s = v0(b'test').noise(b'NOISE', 128)
    assert all(s == v0(b'test').noise(b'NOISE', i) + v0(b'test').noise(b'NOISE', 128 - i, i) for i in range(129))
    assert v0(b'test').summarize() != T.resume(v0(b'test').summarize(), 0).summarize()
    assert v0(b'test').summarize() != v0(v0(b'test').summarize()).summarize()

class Script:
    """Runs ops on the Python transcript and records them with their
    expected results in the driver's line format."""
    def __init__(s):
        s.lines, s.t, s.n = [], None, 0
    h = staticmethod(lambda b: b.hex() if b else '-')
    def new(s, ver, ns):
        s.t = T.new(ns, ver); s.lines.append('N %d %s' % (ver, s.h(ns)))
    def resume(s):
        s.t = T.resume(s.t.summarize(), s.t.v); s.lines.append('R')
    def append(s, d):
        s.t.append(d); s.lines.append('a %s' % s.h(d))
    def commit(s, d):
        s.t.commit(d); s.lines.append('c %s' % s.h(d))
    def fork(s, label):
        s.t = s.t.fork(label); s.lines.append('f %s' % s.h(label))
    def summarize(s):
        s.n += 1; out = s.t.summarize(); s.lines.append('s %s' % out.hex()); return out
    def peek_fork(s, label):
        s.n += 1; out = s.t.fork(label).summarize(); s.lines.append('F %s %s' % (s.h(label), out.hex())); return out
    def noise(s, label, n, seek=0):
        s.n += 1; out = s.t.noise(label, n, seek); s.lines.append('n %s %d %s' % (s.h(label), seek, out.hex())); return out
    def comment(s, c):
        s.lines.append('# ' + c)

def sake(sc, ver, cups, rng):
    """One side's SAKE handshake transcript (cryptography/src/handshake/sake/
    protocol.rs) and CUPS's cipher keys (stream/src/cups/protocol.rs): u64
    times are 8 bytes big-endian, keys 32 bytes; signatures are not
    committed. Both peers reach the same transcript."""
    rb = lambda n: bytes(rng.getrandbits(8) for _ in range(n))
    ns = rb(rng.choice([0, 9, 127, 128, 300]))
    td, tl = rng.getrandbits(64).to_bytes(8, 'big'), rng.getrandbits(64).to_bytes(8, 'big')
    pk_d, pk_l, epk_d, epk_l, secret = rb(32), rb(32), rb(32), rb(32), rb(32)
    sc.comment('SAKE V%d dialer then CUPS V%d' % (ver, cups))
    sc.new(ver, ns)
    sc.fork(b'_COMMONWARE_CRYPTOGRAPHY_HANDSHAKE' if ver == 0 else b'_COMMONWARE_CRYPTOGRAPHY_SAKE')
    if ver == 1:
        sc.commit(b'\x01')
    sc.commit(td); sc.commit(pk_l)
    if ver == 1:
        sc.commit(pk_d)
    sc.commit(epk_d)
    sc.summarize()                      # what the dialer signs in Syn
    if ver == 0:
        sc.commit(pk_d)
    sc.commit(tl); sc.commit(epk_l)
    sc.summarize()                      # what the listener signs in SynAck
    sc.commit(secret)
    sc.peek_fork(b'confirmation_l2d')
    sc.peek_fork(b'confirmation_d2l')
    if cups == 1:
        sc.fork(b'_COMMONWARE_STREAM_CUPS')
        sc.commit(b'\x01')
    sc.noise(b'cipher_l2d', 32)
    sc.noise(b'cipher_d2l', 32)

def fixed(out):
    sc = Script()
    z = bytes(127)
    for ver in (0, 1):
        sc.comment('transcript.rs tests, V%d' % ver)
        sc.new(ver, b'Test-A'); sc.summarize()
        sc.new(ver, b'Test-'); sc.commit(b''); sc.summarize()
        sc.new(ver, b''); sc.commit(b'AB'); sc.summarize()
        sc.new(ver, b''); sc.commit(b'A'); sc.commit(b'B'); sc.summarize()
        sc.new(ver, b''); sc.append(b'A'); sc.commit(b'B'); sc.summarize()
        sc.new(ver, b''); sc.commit(z); sc.commit(b'\x80'); sc.summarize()
        sc.new(ver, b''); sc.commit(z + b'\x7f'); sc.summarize()
        sc.new(ver, b'test'); sc.summarize(); sc.peek_fork(b'fork'); sc.peek_fork(bytes(128))
        sc.noise(b'noise', 32); sc.noise(bytes(128), 32); sc.noise(b'NOISE', 128); sc.noise(b'NOISE', 97, 31)
        sc.resume(); sc.commit(b'x'); sc.summarize()
        sc.new(ver, b''); sc.peek_fork(b''); sc.fork(b'A'); sc.peek_fork(b'B')
        sc.new(ver, b'foo'); sc.append(b'AB'); sc.summarize(); sc.peek_fork(b'pending fork'); sc.noise(b'pending noise', 37)
        sc.new(ver, b'test'); sc.commit(b'DATA'); sc.summarize(); sc.noise(b'shuffle', 80)
        sc.new(ver, bytes(range(256)) * 70)
        sc.summarize(); sc.commit(bytes(16383)); sc.summarize(); sc.append(bytes(1)); sc.summarize(); sc.commit(b''); sc.summarize()
    for ver in (0, 1):
        # the transcript part of transcript.rs's conformance logs (seeds 0..31,
        # see conformance.py): noise 92 = next_u32, next_u64, then 80 bytes
        for seed in range(32):
            ns = seed.to_bytes(8, 'little')[:seed % 8 + 1]
            data = bytes(((seed & 255) + 3 * i) & 255 for i in range(seed % 256))
            sp = len(data) // 2
            sc.comment('conformance V%d seed %d' % (ver, seed))
            sc.new(ver, ns); sc.append(data[:sp]); sc.commit(data[sp:]); sc.summarize()
            sc.peek_fork(b'left'); sc.peek_fork(b'right'); sc.noise(b'noise', 92); sc.noise(b'sample', 16)
            sc.resume(); sc.summarize()
            sc.new(ver, ns); sc.append(data); sc.summarize(); sc.peek_fork(b'pending fork'); sc.noise(b'pending noise', 37)
    rng = random.Random(2026)
    for ver in (0, 1):
        for cups in (0, 1):
            sake(sc, ver, cups, rng)
    open(out, 'w').write('\n'.join(sc.lines) + '\n')
    return sc.n

def rand(out, count, seed):
    rng = random.Random(seed)
    rb = lambda n: bytes(rng.getrandbits(8) for _ in range(n))
    size = lambda: rng.choice([0, 1, 31, 32, 63, 64, 65, 127, 128, 129, rng.randrange(0, 300), rng.randrange(0, 300), rng.randrange(1000, 3000), 16383, 16384])
    files, sc, total = [], Script(), 0
    for i in range(count):
        before = len(sc.lines)
        if i % 5 == 4:
            sake(sc, rng.randrange(2), rng.randrange(2), rng)
        else:
            sc.comment('random %d' % i)
            sc.new(rng.randrange(2), rb(size()))
            for _ in range(rng.randrange(1, 12)):
                op = rng.randrange(9)
                if op < 3:
                    sc.commit(rb(size()))
                elif op == 3:
                    sc.append(rb(size()))
                elif op == 4:
                    sc.fork(rb(rng.choice([0, 5, 30, 128, 200])))
                elif op == 5:
                    sc.resume()
                elif op == 6:
                    sc.peek_fork(rb(rng.choice([0, 5, 30, 130])))
                elif op == 7:
                    sc.noise(rb(rng.choice([0, 5, 30, 130])), rng.choice([1, 8, 32, 63, 64, 65, 200]), rng.choice([0, 0, 1, 4, 63, 64, 100]))
                else:
                    sc.summarize()
            sc.summarize()
        if sum(len(l) + 1 for l in sc.lines) > 900000:
            files.append(sc.lines[:before]); sc.lines = sc.lines[before:]
    files.append(sc.lines)
    for k, lines in enumerate(files):
        open('%s.%d' % (out, k), 'w').write('\n'.join(lines) + '\n')
    return sc.n

if __name__ == '__main__':
    selfcheck()
    if sys.argv[1] == 'fixed':
        print(fixed(sys.argv[2]))
    else:
        print(rand(sys.argv[2], int(sys.argv[3]), int(sys.argv[4])))

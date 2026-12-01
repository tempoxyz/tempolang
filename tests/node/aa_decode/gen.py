# Writes the 0x76 decode-rule vectors for tests/node/aa_decode: one node
# vector per case, a block of one 0x76 transaction whose calls, authorization
# list and validity window are the case's (TempoTransaction::validate, which
# tempo's decoder runs). Only the decode verdict is checked, so signatures
# are fixed 65-byte strings. usage: python3 gen.py <template .txt.gz> <out dir>
import sys, gzip, os
def item(b, i):
    p = b[i]
    if p < 0x80: return ('s', i, i + 1)
    if p < 0xb8: l = p - 0x80; return ('s', i + 1, i + 1 + l)
    if p < 0xc0: ll = p - 0xb7; l = int.from_bytes(b[i + 1:i + 1 + ll], 'big'); return ('s', i + 1 + ll, i + 1 + ll + l)
    if p < 0xf8: l = p - 0xc0; return ('l', i + 1, i + 1 + l)
    ll = p - 0xf7; l = int.from_bytes(b[i + 1:i + 1 + ll], 'big'); return ('l', i + 1 + ll, i + 1 + ll + l)
def dec(b, i=0):
    t, s, e = item(b, i)
    if t == 's': return b[s:e], e
    out = []; j = s
    while j < e:
        v, j = dec(b, j); out.append(v)
    return out, e
def hdr(l, o):
    if l < 56: return bytes([o + l])
    lb = l.to_bytes((l.bit_length() + 7) // 8, 'big'); return bytes([o + 55 + len(lb)]) + lb
def enc(x):
    if isinstance(x, bytes):
        if len(x) == 1 and x[0] < 0x80: return x
        return hdr(len(x), 0x80) + x
    p = b''.join(enc(y) for y in x); return hdr(len(p), 0xc0) + p
def be(n): return n.to_bytes((n.bit_length() + 7) // 8, 'big') if n else b''
SIG = bytes(range(1, 65)) + b'\x1b'
TO = bytes.fromhex('cc' * 20)
CALL = [TO, b'', bytes.fromhex('a9059cbb')]
CREATE = [b'', b'', bytes.fromhex('6000')]
AUTH = [be(42431), bytes.fromhex('ab' * 20), b'', SIG]
# name, calls, authorization list, valid_before, valid_after, 1 = decodes
CASES = [
    ('call', [CALL], [], 0, 0, 1),
    ('create_first', [CREATE], [], 0, 0, 1),
    ('create_then_calls', [CREATE, CALL, CALL], [], 0, 0, 1),
    ('call_with_auth', [CALL], [AUTH], 0, 0, 1),
    ('call_then_create', [CALL, CREATE], [], 0, 0, 0),
    ('two_creates', [CREATE, CREATE], [], 0, 0, 0),
    ('create_last', [CREATE, CALL, CREATE], [], 0, 0, 0),
    ('create_with_auth', [CREATE], [AUTH], 0, 0, 0),
    ('empty_calls', [], [], 0, 0, 0),
    ('window_ok', [CALL], [], 6, 5, 1),
    ('before_only', [CALL], [], 5, 0, 1),
    ('after_only', [CALL], [], 0, 5, 1),
    ('window_equal', [CALL], [], 5, 5, 0),
    ('window_reversed', [CALL], [], 4, 5, 0),
]
def empty_block(num, ts, template):
    # python3 gen.py --block <number> <timestamp> <template>: an empty block
    # at that height and time on stdout (tests/node/max_height)
    tmpl = gzip.open(template, 'rt').read().split('\n')
    raw = bytes.fromhex([l for l in tmpl if l.startswith('R ')][0][2:].strip()[2:])
    blk, _ = dec(raw)
    h = blk[0]; del h[4:]
    inner = h[3]
    inner[2] = bytes(20); inner[8] = be(num); inner[11] = be(ts)
    blk[1] = []
    print('C 42431\nB 1 0x%s 0\nR 0x%s' % ('00' * 32, enc(blk).hex()))
def main():
    if sys.argv[1] == '--block':
        return empty_block(int(sys.argv[2]), int(sys.argv[3]), sys.argv[4])
    tmpl = gzip.open(sys.argv[1], 'rt').read().split('\n')
    raw = bytes.fromhex([l for l in tmpl if l.startswith('R ')][0][2:].strip()[2:])
    out = sys.argv[2]
    with open(os.path.join(out, 'cases'), 'w') as cf:
        for name, calls, auths, vb, va, ok in CASES:
            f = [be(42431), b'', be(1), be(1000000), calls, [], b'', b'', be(vb), be(va), b'', b'', auths, SIG]
            tx = b'\x76' + enc(f)
            blk, _ = dec(raw)
            h = blk[0]; del h[4:]
            inner = h[3]
            inner[2] = bytes(20); inner[8] = be(1); inner[11] = be(1788962400)
            blk[1] = [tx]
            with open(os.path.join(out, name + '.txt'), 'w') as o:
                o.write('C 42431\nB 1 0x%s 1\nR 0x%s\n' % ('00' * 32, enc(blk).hex()))
            cf.write('%s %d\n' % (name, ok))
main()

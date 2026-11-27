#!/usr/bin/env python3
# Non-canonical copies for tests/node/build_bench's precls run: every K-th
# 0x76 transaction of drivers/node_load.tl's kind 8 (an expiring nonce
# paying its fee in a named token) on stdin's X lines gets its gas limit
# encoded with a leading zero byte (same value, same signing payload): the
# strict decoder (src-tl/rlp.tl RLP_E_LEADZERO) refuses it, so it gets no
# pre-classified block and node/propose.tl pr_classify drops it.
# usage: noncanon.py <K> < input > output   (K 0: unchanged)
import sys

def item(b, i):
    x = b[i]
    if x < 0x80:
        return i, 1, i + 1
    if x < 0xb8:
        return i + 1, x - 0x80, i + 1 + x - 0x80
    if x < 0xc0:
        l = x - 0xb7
        n = int.from_bytes(b[i + 1:i + 1 + l], 'big')
        return i + 1 + l, n, i + 1 + l + n
    if x < 0xf8:
        return i + 1, x - 0xc0, i + 1 + x - 0xc0
    l = x - 0xf7
    n = int.from_bytes(b[i + 1:i + 1 + l], 'big')
    return i + 1 + l, n, i + 1 + l + n

def hdr(n, off):
    if n < 56:
        return bytes([off + n])
    nb = n.to_bytes((n.bit_length() + 7) // 8, 'big')
    return bytes([off + 55 + len(nb)]) + nb

k = int(sys.argv[1])
c = 0
for line in sys.stdin:
    f = line.split()
    if k > 0 and len(f) == 4 and f[0] == 'X' and f[2] == '8':
        c += 1
        if c % k == 0:
            b = bytes.fromhex(f[3][2:])
            p, n, e = item(b, 1)
            its = []
            i = p
            while i < e:
                _, _, j = item(b, i)
                its.append(b[i:j])
                i = j
            s, l, _ = item(its[3], 0)
            v = b'\x00' + its[3][s:s + l]
            its[3] = hdr(len(v), 0x80) + v
            body = b''.join(its)
            f[3] = '0x' + (b'\x76' + hdr(len(body), 0xc0) + body).hex()
            line = ' '.join(f) + '\n'
    sys.stdout.write(line)

#!/usr/bin/env python3
# tests/node/xe_x3/rcpt.py: the named transactions' receipts in a chain the
# builder printed with TL_NB_RCPT=1 (drivers/node_build_xe.tl: "Q <number>
# <k> <status> <gas used> <cumulative gas>" per transaction, then the
# block's "B" and "R <block RLP>" lines). For each name of <names> (adv.sh's
# "<name> 0x<signed bytes>"), "<name> blk=<n> pos=<k> status=<s> gas=<g>
# cum=<c>" from the block holding it (its position by decoding the block's
# transaction list), or "<name> missing".
# usage: rcpt.py <names> <builder output>
import sys

def item(b, o):
    t = b[o]
    if t < 0x80:
        return o, o + 1, False
    if t < 0xb8:
        return o + 1, o + 1 + t - 0x80, False
    if t < 0xc0:
        n = t - 0xb7
        l = int.from_bytes(b[o + 1:o + 1 + n], 'big')
        return o + 1 + n, o + 1 + n + l, False
    if t < 0xf8:
        return o + 1, o + 1 + t - 0xc0, True
    n = t - 0xf7
    l = int.from_bytes(b[o + 1:o + 1 + n], 'big')
    return o + 1 + n, o + 1 + n + l, True

def items(b, s, e):
    out = []
    while s < e:
        a, z, lst = item(b, s)
        out.append((a, z, lst, s))
        s = z
    return out

names = []
for ln in open(sys.argv[1]):
    f = ln.split()
    if len(f) == 2:
        names.append((f[0], bytes.fromhex(f[1][2:] if f[1].startswith('0x') else f[1])))
q = {}
blocks = []
num = None
for ln in open(sys.argv[2]):
    f = ln.split()
    if not f:
        continue
    if f[0] == 'Q' and len(f) == 6:
        q[(int(f[1]), int(f[2]))] = (f[3], f[4], f[5])
    elif f[0] == 'B' and len(f) >= 3:
        num = int(f[1])
    elif f[0] == 'R' and len(f) == 2 and num is not None:
        blocks.append((num, bytes.fromhex(f[1][2:] if f[1].startswith('0x') else f[1])))
for nm, raw in names:
    hit = None
    for n, b in blocks:
        a, z, _ = item(b, 0)
        parts = items(b, a, z)
        if len(parts) < 2:
            continue
        ta, tz, _, _ = parts[1]
        for k, (xa, xz, lst, xs) in enumerate(items(b, ta, tz)):
            body = b[xs:xz] if lst else b[xa:xz]
            if body == raw:
                hit = (n, k)
    if hit is None:
        print(nm, 'missing')
        continue
    r = q.get(hit)
    if r is None:
        print(nm, 'blk=%d pos=%d status=? gas=? cum=?' % hit)
    else:
        print(nm, 'blk=%d pos=%d status=%s gas=%s cum=%s' % (hit[0], hit[1], r[0], r[1], r[2]))

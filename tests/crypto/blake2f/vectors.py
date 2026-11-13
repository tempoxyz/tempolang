#!/usr/bin/env python3
"""EIP-152 blake2f vectors for src-tl/crypto/drivers/blake2f.tl: a direct
Python F (RFC 7693 3.2, any round count), self-checked by hashing messages
with it and comparing with hashlib.blake2b, then random rounds, states,
messages, counters and flags, plus random malformed inputs (wrong length,
final flag > 1). usage: vectors.py OUT COUNT SEED"""
import hashlib, random, struct, sys

M = (1 << 64) - 1
IV = [0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
      0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179]
SIGMA = [[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],[14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3],
         [11,8,12,0,5,2,15,13,10,14,3,6,7,1,9,4],[7,9,3,1,13,12,11,14,2,6,5,10,4,0,15,8],
         [9,0,5,7,2,4,10,15,14,1,11,12,6,8,3,13],[2,12,6,10,0,11,8,3,4,13,7,5,15,14,1,9],
         [12,5,1,15,14,13,4,10,0,7,6,3,9,2,8,11],[13,11,7,14,12,1,3,9,5,0,15,4,8,6,2,10],
         [6,15,14,9,11,3,0,8,12,2,13,7,1,4,10,5],[10,2,8,4,7,6,1,5,15,11,9,14,3,12,13,0]]

def ror(x, n):
    return ((x >> n) | (x << (64 - n))) & M

def F(rounds, h, m, t0, t1, f):
    v = h[:] + IV[:]
    v[12] ^= t0
    v[13] ^= t1
    if f:
        v[14] ^= M
    def g(a, b, c, d, x, y):
        v[a] = (v[a] + v[b] + x) & M; v[d] = ror(v[d] ^ v[a], 32)
        v[c] = (v[c] + v[d]) & M; v[b] = ror(v[b] ^ v[c], 24)
        v[a] = (v[a] + v[b] + y) & M; v[d] = ror(v[d] ^ v[a], 16)
        v[c] = (v[c] + v[d]) & M; v[b] = ror(v[b] ^ v[c], 63)
    for r in range(rounds):
        s = SIGMA[r % 10]
        g(0, 4, 8, 12, m[s[0]], m[s[1]]); g(1, 5, 9, 13, m[s[2]], m[s[3]])
        g(2, 6, 10, 14, m[s[4]], m[s[5]]); g(3, 7, 11, 15, m[s[6]], m[s[7]])
        g(0, 5, 10, 15, m[s[8]], m[s[9]]); g(1, 6, 11, 12, m[s[10]], m[s[11]])
        g(2, 7, 8, 13, m[s[12]], m[s[13]]); g(3, 4, 9, 14, m[s[14]], m[s[15]])
    return [h[i] ^ v[i] ^ v[i + 8] for i in range(8)]

def b2b(data):  # unkeyed blake2b-512 through F, to check F against hashlib
    h = IV[:]
    h[0] ^= 0x01010040
    blocks = [data[i:i + 128] for i in range(0, len(data), 128)] or [b""]
    for k, blk in enumerate(blocks):
        last = k == len(blocks) - 1
        t = len(data) if last else 128 * (k + 1)
        m = list(struct.unpack("<16Q", blk.ljust(128, b"\0")))
        h = F(12, h, m, t & M, t >> 64, last)
    return struct.pack("<8Q", *h)

def enc(rounds, h, m, t0, t1, f):
    return struct.pack(">I", rounds) + struct.pack("<8Q", *h) + struct.pack("<16Q", *m) + struct.pack("<2Q", t0, t1) + bytes([f])

out, count, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
rng = random.Random(seed)
for n in (0, 1, 127, 128, 129, 300):
    d = bytes(rng.randrange(256) for _ in range(n))
    assert b2b(d) == hashlib.blake2b(d).digest(), n
with open(out, "w") as fo:
    fo.write("# seed %d\n" % seed)
    for i in range(count):
        rounds = rng.choice([0, 1, 9, 10, 11, 12, 20, rng.randrange(0, 64)])
        h = [rng.getrandbits(64) for _ in range(8)]
        m = [rng.getrandbits(64) for _ in range(16)]
        t0, t1, f = rng.getrandbits(64), rng.getrandbits(64), rng.randrange(2)
        inp = enc(rounds, h, m, t0, t1, f)
        if i % 10 == 9:
            bad = rng.randrange(3)
            if bad == 0:
                inp = inp[:-1 - rng.randrange(20)]
            elif bad == 1:
                inp = inp + bytes(rng.randrange(1, 20))
            else:
                inp = inp[:212] + bytes([rng.randrange(2, 256)])
            fo.write("b %s fail\n" % (inp.hex() or "-"))
        else:
            fo.write("b %s %s\n" % (inp.hex(), struct.pack("<8Q", *F(rounds, h, m, t0, t1, f)).hex()))
print(count)

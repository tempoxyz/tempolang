#!/usr/bin/env python3
"""Random RIPEMD-160 vectors for src-tl/crypto/drivers/ripemd160.tl from
hashlib (OpenSSL's ripemd160), cross-checked with pycryptodome when it is
installed. usage: vectors.py OUT COUNT SEED"""
import hashlib, random, sys

def rmd(b):
    d = hashlib.new("ripemd160", b).hexdigest()
    try:
        from Crypto.Hash import RIPEMD160
        assert RIPEMD160.new(b).hexdigest() == d
    except ImportError:
        pass
    return d

out, count, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
rng = random.Random(seed)
edge = [0, 1, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 129, 1000]
with open(out, "w") as f:
    f.write("# seed %d\n" % seed)
    for i in range(count):
        n = edge[i] if i < len(edge) else rng.choice([rng.randrange(0, 200), rng.randrange(0, 5000)])
        m = bytes(rng.randrange(256) for _ in range(n))
        h = m.hex() or "-"
        if i % 4 == 3:
            f.write("p %s %s\n" % (h, "00" * 12 + rmd(m)))
        else:
            f.write("r %s %s\n" % (h, rmd(m)))
print(count)

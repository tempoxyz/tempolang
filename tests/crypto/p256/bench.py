#!/usr/bin/env python3
"""Throughput: P-256 verifies/s (CPU time of the child) of the tl0 driver on
N valid low-s signatures from 'cryptography'. usage: bench.py DRIVER [N]"""
import random, resource, subprocess, sys
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, utils

N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
drv = sys.argv[1]
n = int(sys.argv[2]) if len(sys.argv) > 2 else 300
rng = random.Random(7)
lines = []
for i in range(n):
    if i % 10 == 0:
        k = ec.derive_private_key(rng.randrange(1, N), ec.SECP256R1())
        pn = k.public_key().public_numbers()
    d = rng.randbytes(32)
    r, s = utils.decode_dss_signature(k.sign(d, ec.ECDSA(utils.Prehashed(hashes.SHA256()))))
    s = min(s, N - s)
    lines.append("P %s %064x %064x %064x %064x 0" % (d.hex(), r, s, pn.x, pn.y))
data = ("\n".join(lines) + "\n").encode()
r0 = resource.getrusage(resource.RUSAGE_CHILDREN)
out = subprocess.run([drv], input=data, capture_output=True).stdout
r1 = resource.getrusage(resource.RUSAGE_CHILDREN)
t = (r1.ru_utime + r1.ru_stime) - (r0.ru_utime + r0.ru_stime)
assert b"bad" not in out, out[-300:]
print("tl0 %.0f p256 verifies/s CPU (%d in %.3fs, incl. process start)" % (n / t, n, t))

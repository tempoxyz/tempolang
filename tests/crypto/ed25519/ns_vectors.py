#!/usr/bin/env python3
# commonware namespaced-signature vectors (test data only): Signer::sign(ns,
# msg) signs union_unique(ns, msg) = varint(len(ns)) || ns || msg (LEB128,
# commonware_codec's usize).  Appends to OUT/in.txt and OUT/expected.txt:
#   m SK NS MSG      -> SIG (from 'cryptography' over the union_unique bytes)
#   n PK SIG NS MSG  -> ok, plus bad lines for a moved namespace boundary
# usage: ns_vectors.py OUT [N] [SEED]; prints the number of lines added.
import random, sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization

def varint(n):
    out = bytearray()
    while n >= 128:
        out.append((n & 127) | 128)
        n >>= 7
    out.append(n)
    return bytes(out)

def hx(b):
    return b.hex() if b else "-"

out = sys.argv[1]
n = int(sys.argv[2]) if len(sys.argv) > 2 else 16
rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
lines, exp = [], []
lens = [0, 1, 5, 127, 128, 129, 300] + ([16384] if n >= 16 else []) + [rng.randrange(0, 400) for _ in range(n)]
for i, nl in enumerate(lens):
    sk = bytes(rng.randrange(256) for _ in range(32))
    ns = (b"_COMMONWARE_P2P_" * 1100)[:nl] if i % 2 == 0 else bytes(rng.randrange(256) for _ in range(nl))
    msg = bytes(rng.randrange(256) for _ in range(rng.randrange(0, 200)))
    key = Ed25519PrivateKey.from_private_bytes(sk)
    pk = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    sig = key.sign(varint(len(ns)) + ns + msg)
    lines.append("m %s %s %s" % (sk.hex(), hx(ns), hx(msg))); exp.append(sig.hex())
    lines.append("n %s %s %s %s" % (pk.hex(), sig.hex(), hx(ns), hx(msg))); exp.append("ok")
    if msg:
        # the first message byte moved into the namespace: different payload
        lines.append("n %s %s %s %s" % (pk.hex(), sig.hex(), hx(ns + msg[:1]), hx(msg[1:]))); exp.append("bad")
with open(out + "/in.txt", "a") as f:
    f.write("".join(l + "\n" for l in lines))
with open(out + "/expected.txt", "a") as f:
    f.write("".join(l + "\n" for l in exp))
print(len(lines))

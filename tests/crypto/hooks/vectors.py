#!/usr/bin/env python3
# Vector generator for src-tl/crypto/drivers/hooks.tl (test data only):
# random coincurve (libsecp256k1) signatures, their high-s twins (status 2,
# Tempo/alloy reject s > n/2), bad parity values and invalid r.
import os, random, sys
import coincurve
from Crypto.Hash import keccak
N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
out = sys.argv[1]
rng = random.Random(0x686f6f6b)
vec, exp = [], []
def addr(pk):
    k = keccak.new(digest_bits=256); k.update(pk.format(compressed=False)[1:])
    return k.hexdigest()[24:]
for _ in range(150):
    sk = coincurve.PrivateKey(rng.getrandbits(256).to_bytes(32, "big"))
    h = rng.getrandbits(256).to_bytes(32, "big")
    sig = sk.sign_recoverable(h, hasher=None)
    r, s, v = sig[:32].hex(), int.from_bytes(sig[32:64], "big"), sig[64]
    a = addr(sk.public_key)
    vec.append("%s %d %s %064x" % (h.hex(), v, r, s)); exp.append("0 " + a)
    vec.append("%s %d %s %064x" % (h.hex(), v ^ 1, r, N - s)); exp.append("2")
vec.append("%064x %d %064x %064x" % (1, 2, 5, 5)); exp.append("2")
vec.append("%064x %d %064x %064x" % (1, 0, 0, 5)); exp.append("2")
vec.append("%064x %d %064x %064x" % (1, 0, N, 5)); exp.append("2")
open(os.path.join(out, "vectors.txt"), "w").write("\n".join(vec) + "\n")
open(os.path.join(out, "expected.txt"), "w").write("\n".join(exp) + "\n")
print(len(vec))

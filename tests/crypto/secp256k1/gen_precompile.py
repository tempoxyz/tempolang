#!/usr/bin/env python3
"""Generates precompile_vectors.txt for the ecrecover precompile (0x01):
"<input hex or -> <expected output hex or ->" per line. The oracle is
geth's semantics over coincurve (libsecp256k1): input right-padded to 128
bytes, v a 32-byte word equal to 27 or 28, r and s in [1, n-1], output the
address left-padded to 32 bytes, else empty. Includes go-ethereum's
core/vm/testdata/precompiles/ecRecover.json (copied as ecRecover.json).
usage: gen_precompile.py > precompile_vectors.txt"""
import json, os, random
import coincurve
from Crypto.Hash import keccak

P = 2**256 - 2**32 - 977
N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
here = os.path.dirname(os.path.abspath(__file__))
rng = random.Random(6979)


def oracle(inp):
    b = (inp + bytes(128))[:128]
    h, vw, r, s = b[:32], b[32:64], int.from_bytes(b[64:96], "big"), int.from_bytes(b[96:], "big")
    if any(vw[:31]) or vw[31] not in (27, 28) or not (1 <= r < N and 1 <= s < N):
        return b""
    try:
        pk = coincurve.PublicKey.from_signature_and_message(b[64:] + bytes([vw[31] - 27]), h, hasher=None)
    except Exception:
        return b""
    k = keccak.new(digest_bits=256)
    k.update(pk.format(compressed=False)[1:])
    return bytes(12) + k.digest()[12:]


rows = []


def add(inp, expect=None):
    got = oracle(inp)
    if expect is not None:
        assert got == expect, (inp.hex(), got.hex(), expect.hex())
    rows.append("%s %s" % (inp.hex() or "-", got.hex() or "-"))


for t in json.load(open(os.path.join(here, "ecRecover.json"))):
    add(bytes.fromhex(t["Input"]), bytes.fromhex(t["Expected"]))


def w(x):
    return x.to_bytes(32, "big")


def sign(seed_key=None):
    key = coincurve.PrivateKey(w(rng.randrange(1, N)))
    h = w(rng.getrandbits(256))
    sig = key.sign_recoverable(h, hasher=None)
    return h, sig[64], int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:64], "big")


for i in range(120):
    h, rid, r, s = sign()
    vv = 27 + rid
    add(h + w(vv) + w(r) + w(s))
    kind = i % 12
    if kind == 0:
        add(h + w(vv) + w(r) + w(N - s))          # high s: allowed
    elif kind == 1:
        add(h + w(55 - vv) + w(r) + w(s))         # other parity
    elif kind == 2:
        add(h + w(rid) + w(r) + w(s))             # v = 0/1: rejected
    elif kind == 3:
        add(h + w(vv + 256) + w(r) + w(s))        # upper bits set
    elif kind == 4:
        add(h + w(vv | (1 << 255)) + w(r) + w(s))
    elif kind == 5:
        add(h + w(vv) + w(r) + w(s + N if s + N < 2**256 else s))
    elif kind == 6:
        add(h + w(vv) + w(r + N if r + N < 2**256 else r) + w(s))
    elif kind == 7:
        add((h + w(vv) + w(r) + w(s))[:rng.randrange(0, 128)])   # truncated
    elif kind == 8:
        add(h + w(vv) + w(r) + w(s) + os.urandom(rng.randrange(1, 64)))  # extra ignored
    elif kind == 9:
        add(w(0) + w(vv) + w(r) + w(s))           # zero hash
    elif kind == 10:
        add(h + w(29) + w(r) + w(s))
    else:
        add(h + w(vv) + w(rng.getrandbits(256)) + w(rng.getrandbits(256)))

h = w(rng.getrandbits(256))
for v in (27, 28):
    for r in (0, 1, 2, N - 1, N, N + 1, P - 1, P, 2**256 - 1):
        for s in (0, 1, N // 2, N // 2 + 1, N - 1, N, 2**256 - 1):
            add(h + w(v) + w(r) + w(s))
add(b"")
add(bytes(128))
for line in rows:
    print(line)


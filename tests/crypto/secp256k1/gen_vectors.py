#!/usr/bin/env python3
"""Vector generator for the tl0 ecrecover driver (oracle: coincurve, i.e.
libsecp256k1). Writes vectors.txt ("hash r s recid" per line) and
expected.txt (pubkey X||Y hex or "fail", then " low"/" high" for s, then
for a recovered key " " and its address keccak256(X||Y)[12..32]).

usage: gen_vectors.py OUTDIR [N_RANDOM] [SEED]
"""
import os, random, sys
import coincurve
from Crypto.Hash import keccak

P = 2**256 - 2**32 - 977
N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141

out = sys.argv[1]
count = int(sys.argv[2]) if len(sys.argv) > 2 else 200
rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
vec, exp = [], []


def h32(x):
    return "%064x" % x


def lows(s):
    return "low" if s <= N // 2 else "high"


def oracle(h, r, s, recid):
    """libsecp256k1's recovery under Ethereum's rules, or None."""
    if not (1 <= r < N and 1 <= s < N) or recid not in (0, 1):
        return None
    sig = r.to_bytes(32, "big") + s.to_bytes(32, "big") + bytes([recid])
    try:
        pk = coincurve.PublicKey.from_signature_and_message(sig, h.to_bytes(32, "big"), hasher=None)
    except Exception:
        return None
    return pk.format(compressed=False)[1:].hex()


def add(h, r, s, v, expect=None):
    recid = v - 27 if v in (27, 28) else v
    got = oracle(h, r, s, recid)
    if expect is not None:
        assert got == expect, (h32(h), got, expect)
    vec.append("%s %s %s %d" % (h32(h), h32(r), h32(s), v))
    exp.append("%s %s %s" % (got, lows(s), address(got)) if got else "fail %s" % lows(s))


def address(pub_hex):
    k = keccak.new(digest_bits=256)
    k.update(bytes.fromhex(pub_hex))
    return k.hexdigest()[24:]


# Published vectors, checked against their known addresses.
published = [
    # go-ethereum core/vm ecrecover precompile test (v = 28).
    (0x18c547e4f7b0f325ad1e56f57e26c745b09a3e503d86e00e5255ff7f715d3d1c,
     0x73b1693892219d736caba55bdb67216e485557ea6b6af75f37096c9aa6a5a75f,
     0xeeb940b1d03b21e36b0e47e79769f095fe2ab855bd91e3a38756b7d75a9c4549, 28,
     "a94f5374fce5edbc8e2a8697c15331677e6ebf0b"),
    # EIP-155 example transaction (key 0x46..46, v = 37 -> recid 0).
    (0xdaf5a779ae972f972197303d7b574746c7ef83eadac0f2791ad23db92e4c8e53,
     0x28ef61340bd939bc2195fe537567866003e1a15d3c71ff63e1590620aa636276,
     0x67cbe9d8997f761aecb703304b3800ccf555c9f3dc64214b297fb1966a3b6d83, 0,
     "9d8a62f656a8d1615c1294fd71e9cfb3e4855a4f"),
]
for h, r, s, v, addr in published:
    pub = oracle(h, r, s, v - 27 if v in (27, 28) else v)
    assert pub and address(pub) == addr, ("published vector mismatch", addr)
    add(h, r, s, v)

# Random keys signing random hashes (libsecp normalizes to low s), plus the
# high-s twin (n - s, recid ^ 1) that recovers the same key.
for i in range(count):
    key = coincurve.PrivateKey(rng.getrandbits(256).to_bytes(32, "big") if True else None)
    h = rng.getrandbits(256)
    if i % 50 == 1:
        h = 0
    if i % 50 == 2:
        h = 2**256 - 1  # >= n: reduced mod n
    if i % 50 == 3:
        h = N  # == n: z = 0 mod n
    sig = key.sign_recoverable(h.to_bytes(32, "big"), hasher=None)
    r, s, rid = int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:64], "big"), sig[64]
    pub = key.public_key.format(compressed=False)[1:].hex()
    add(h, r, s, rid if i % 3 else 27 + rid, expect=pub)
    if i % 4 == 0:
        add(h, r, N - s, (rid ^ 1), expect=pub)

# Random (r, s, recid): recovers some key or fails; libsecp decides.
for i in range(count // 4):
    add(rng.getrandbits(256), rng.getrandbits(256) % N, rng.getrandbits(256) % N, rng.randrange(2))


def non_x(start):
    x = start
    while pow((x ** 3 + 7) % P, (P - 1) // 2, P) == 1:
        x += 1
    return x


h, r, s = 0x1234, 0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798, 0x5678
invalid = [
    (h, 0, s, 0), (h, r, 0, 0), (h, N, s, 0), (h, r, N, 1), (h, N + 1, s, 1),
    (h, r, N + 5, 0), (h, 2**256 - 1, s, 0), (h, r, 2**256 - 1, 1),
    (h, non_x(1), s, 0), (h, non_x(2**200), s, 1), (h, non_x(N - 2**20), s, 0),
    (h, r, s, 2), (h, r, s, 3), (h, r, s, 29), (h, r, s, 26),
]
for h, r, s, v in invalid:
    vec.append("%s %s %s %d" % (h32(h), h32(r), h32(s), v))
    exp.append("fail %s" % lows(s))

# A valid point R whose recovery hits infinity: u1*G + u2*R = 0 when
# s*R = z*G, i.e. R = G (r = Gx, y even -> recid 0) and s = z.
add(5, r if False else 0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798, 5, 0)

open(os.path.join(out, "vectors.txt"), "w").write("\n".join(vec) + "\n")
open(os.path.join(out, "expected.txt"), "w").write("\n".join(exp) + "\n")
print(len(vec), "vectors")

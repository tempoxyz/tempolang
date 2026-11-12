#!/usr/bin/env python3
"""Signing vectors for secp256k1_sign.tl. usage: gen_sign.py OUTDIR N SEED

Writes OUTDIR/sign_in.txt ("key hash" hex per line), sign_exp.txt (r || s
|| recid from coincurve's sign_recoverable, i.e. libsecp256k1 with its
RFC 6979 nonce) and recover_exp.txt (the uncompressed public key X || Y,
for the round trip through ecrecover). The first lines are the published
secp256k1 RFC 6979 vectors (bitcoinjs-lib / python-ecdsa fixtures: key,
sha256(message), expected k), checked here against an independent
RFC 6979 implementation and their published low-s signatures; then edge
keys (1, n-1, 2^128, ...), edge hashes (0, n, 2^256-1) and N random cases."""
import hashlib, hmac, os, random, sys
import coincurve

N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141

def rfc6979_k(key, h):
    x = key.to_bytes(32, "big")
    hm = (int.from_bytes(h, "big") % N).to_bytes(32, "big")
    K, V = b"\0" * 32, b"\1" * 32
    K = hmac.new(K, V + b"\0" + x + hm, hashlib.sha256).digest()
    V = hmac.new(K, V, hashlib.sha256).digest()
    K = hmac.new(K, V + b"\1" + x + hm, hashlib.sha256).digest()
    V = hmac.new(K, V, hashlib.sha256).digest()
    while True:
        V = hmac.new(K, V, hashlib.sha256).digest()
        k = int.from_bytes(V, "big")
        if 1 <= k < N:
            return k
        K = hmac.new(K, V + b"\0", hashlib.sha256).digest()
        V = hmac.new(K, V, hashlib.sha256).digest()

# (key, message, k, r, s) published for secp256k1 + SHA-256 + RFC 6979.
PUBLISHED = [
    (1, b"Satoshi Nakamoto",
     0x8F8A276C19F4149656B280621E358CCE24F5F52542772691EE69063B74F15D15,
     0x934b1ea10a4b3c1757e2b0c017d0b6143ce3c9a7e6a4a49860d7a6ab210ee3d8,
     0x2442ce9d2b916064108014783e923ec36b49743e2ffa1c4496f01a512aafd9e5),
    (1, b"All those moments will be lost in time, like tears in rain. Time to die...",
     0x38AA22D72376B4DBC472E06C3BA403EE0A394DA63FC58D88686C611ABA98D6B3,
     0x8600dbd41e348fe5c9465ab92d23e3db8b98b873beecd930736488696438cb6b,
     0x547fe64427496db33bf66019dacbf0039c04199abb0122918601db38a72cfc21),
    (N - 1, b"Satoshi Nakamoto",
     0x33A19B60E25FB6F4435AF53A3D42D493644827367E6453928554F43E49AA6F90,
     0xfd567d121db66e382991534ada77a6bd3106f0a1098c231e47993447cd6af2d0,
     0x6b39cd0eb1bc8603e159ef5c20a5c8ad685a45b06ce9bebed3f153d10d93bed5),
    (0xf8b8af8ce3c7cca5e300d33939540c10d45ce001b8f252bfbc57ba0342904181, b"Alan Turing",
     0x525A82B70E67874398067543FD84C83D30C175FDC45FDEEE082FE13B1D7CFDF1,
     0x7063ae83e7f62bbb171798131b4a0564b956930092b33b07b395615d9ec7e15c,
     0x58dfcc1e00a35e1572f366ffe34ba0fc47db1e7189759b9fb233c5b05ab388ea),
]

def main():
    out, n, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    rng = random.Random(seed)
    cases, pub_ok = [], 0
    for key, msg, k, r, s in PUBLISHED:
        h = hashlib.sha256(msg).digest()
        assert rfc6979_k(key, h) == k, ("published k mismatch", msg)
        sig = coincurve.PrivateKey(key.to_bytes(32, "big")).sign_recoverable(h, hasher=None)
        if int.from_bytes(sig[:32], "big") == r and int.from_bytes(sig[32:64], "big") == s:
            pub_ok += 1
        cases.append((key, h))
    edge_keys = [1, 2, 3, N - 1, N - 2, N // 2, 1 << 128, (1 << 255) - 19, 0xdeadbeef]
    edge_hashes = [0, 1, N - 1, N, N + 1, (1 << 256) - 1, 1 << 255]
    for key in edge_keys:
        for hv in edge_hashes:
            cases.append((key, hv.to_bytes(32, "big")))
    for _ in range(n):
        key = rng.randrange(1, N)
        cases.append((key, rng.getrandbits(256).to_bytes(32, "big")))
    with open(os.path.join(out, "sign_in.txt"), "w") as fi, \
         open(os.path.join(out, "sign_exp.txt"), "w") as fe, \
         open(os.path.join(out, "recover_exp.txt"), "w") as fr:
        for key, h in cases:
            pk = coincurve.PrivateKey(key.to_bytes(32, "big"))
            sig = pk.sign_recoverable(h, hasher=None)
            fi.write("%064x %s\n" % (key, h.hex()))
            fe.write(sig.hex() + "\n")
            fr.write(pk.public_key.format(compressed=False)[1:].hex() + "\n")
        # Invalid keys: 0, n, 2^256 - 1 must be rejected with result 2.
        for key in (0, N, (1 << 256) - 1):
            fi.write("%064x %s\n" % (key, "11" * 32))
            fe.write("err 2\n")
    print(len(cases) + 3, pub_ok)

main()

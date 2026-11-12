#!/usr/bin/env python3
"""P-256 vector generator for tests/crypto/p256/run.sh (vectors only).

usage: gen_vectors.py OUTFILE [N_RANDOM] [SEED]

Writes 'P hash r s x y expected' lines (hex, expected 0 valid / 2 invalid)
for the tl0 driver src-tl/crypto/drivers/p256.tl:
  - Wycheproof ecdsa_secp256r1_sha256 (P1363 and DER, digest = sha256(msg));
  - random keys and digests signed with 'cryptography', plus invalid
    variants (high s, r/s 0 or >= n, wrong digest, bad public keys).
expected follows Tempo's verify_p256_signature_internal: s <= n/2, then
ECDSA verification of the prehashed digest (here: OpenSSL through
'cryptography', with r, s in [1, n-1] and the key on the curve).
"""
import hashlib, json, os, random, sys
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, utils
from cryptography.exceptions import InvalidSignature

P = 2**256 - 2**224 + 2**192 + 2**96 - 1
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
NH = N // 2
HERE = os.path.dirname(os.path.abspath(__file__))


def oracle(digest, r, s, x, y):
    if s > NH:
        return 2
    if not (1 <= r < N and 1 <= s < N):
        return 2
    try:
        pub = ec.EllipticCurvePublicNumbers(x, y, ec.SECP256R1()).public_key()
    except ValueError:
        return 2
    try:
        pub.verify(utils.encode_dss_signature(r, s), digest,
                   ec.ECDSA(utils.Prehashed(hashes.SHA256())))
        return 0
    except InvalidSignature:
        return 2


def line(digest, r, s, x, y, exp=None):
    if exp is None:
        exp = oracle(digest, r, s, x, y)
    return "P %s %064x %064x %064x %064x %d" % (digest.hex(), r, s, x, y, exp)


def wycheproof(out):
    n_p1363 = n_der = 0
    f = os.path.join(HERE, "wycheproof_ecdsa_secp256r1_sha256_p1363_test.json")
    for g in json.load(open(f))["testGroups"]:
        x, y = int(g["publicKey"]["wx"], 16), int(g["publicKey"]["wy"], 16)
        for t in g["tests"]:
            sig = bytes.fromhex(t["sig"])
            if len(sig) != 64:
                continue
            d = hashlib.sha256(bytes.fromhex(t["msg"])).digest()
            r, s = int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big")
            exp = oracle(d, r, s, x, y)
            # Cross-check the oracle against Wycheproof's own verdict.
            wy = 0 if t["result"] in ("valid", "acceptable") and s <= NH else 2
            assert exp == wy, ("wycheproof p1363 disagrees", t["tcId"])
            out.append(line(d, r, s, x, y, exp))
            n_p1363 += 1
    f = os.path.join(HERE, "wycheproof_ecdsa_secp256r1_sha256_test.json")
    for g in json.load(open(f))["testGroups"]:
        x, y = int(g["publicKey"]["wx"], 16), int(g["publicKey"]["wy"], 16)
        for t in g["tests"]:
            try:
                r, s = utils.decode_dss_signature(bytes.fromhex(t["sig"]))
            except Exception:
                continue
            if r < 0 or s < 0 or r >= 2**256 or s >= 2**256:
                continue
            d = hashlib.sha256(bytes.fromhex(t["msg"])).digest()
            exp = oracle(d, r, s, x, y)
            if t["result"] == "valid":
                assert exp == (0 if s <= NH else 2), ("wycheproof der", t["tcId"])
            out.append(line(d, r, s, x, y, exp))
            n_der += 1
    return n_p1363, n_der


def random_cases(out, n, rng):
    for i in range(n):
        k = ec.derive_private_key(rng.randrange(1, N), ec.SECP256R1())
        pn = k.public_key().public_numbers()
        x, y = pn.x, pn.y
        d = rng.randbytes(32)
        if i % 17 == 0:
            d = b"\xff" * 32
        elif i % 19 == 0:
            d = (N + rng.randrange(0, 2**256 - N)).to_bytes(32, "big")
        elif i % 23 == 0:
            d = bytes(32)
        r, s = utils.decode_dss_signature(
            k.sign(d, ec.ECDSA(utils.Prehashed(hashes.SHA256()))))
        lo = s if s <= NH else N - s
        hi = N - lo
        out.append(line(d, r, lo, x, y))          # valid
        v = i % 12
        if v == 0:
            out.append(line(d, r, hi, x, y))      # high s
        elif v == 1:
            out.append(line(d, 0, lo, x, y))
        elif v == 2:
            out.append(line(d, r, 0, x, y))
        elif v == 3:
            out.append(line(d, r + N if r + N < 2**256 else N, lo, x, y))
        elif v == 4:
            out.append(line(d, N, lo, x, y))
        elif v == 5:
            out.append(line(d, r, N, x, y))
        elif v == 6:
            e = bytearray(d)
            e[rng.randrange(32)] ^= 1 << rng.randrange(8)
            out.append(line(bytes(e), r, lo, x, y))
        elif v == 7:
            out.append(line(d, r, lo, x, (y + 1) % P))   # off curve
        elif v == 8:
            out.append(line(d, r, lo, x, P - y))         # negated key
        elif v == 9:
            out.append(line(d, r, lo, x + P if x + P < 2**256 else x, y))
            out.append(line(d, r, lo, x, y + P if y + P < 2**256 else y))
        elif v == 10:
            out.append(line(d, r, lo, 0, 0))
        else:
            out.append(line(d, (r + 1) % N, lo, x, y))


def main():
    path = sys.argv[1]
    n = int(sys.argv[2]) if len(sys.argv) > 2 else 200
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    out = []
    a, b = wycheproof(out)
    random_cases(out, n, rng)
    # Real Tempo P256 approvals (from the node vectors): must verify.
    nt = 0
    for ln in open(os.path.join(HERE, "tempo_txs.txt")):
        f = ln.split()
        if f and f[0] == "P":
            v = [int(t, 16) for t in f[2:6]]
            assert oracle(bytes.fromhex(f[1]), *v) == 0 and f[6] == "0", ln
            out.append(ln.strip())
            nt += 1
    with open(path, "w") as f:
        f.write("\n".join(out) + "\n")
    print("wycheproof p1363 %d der %d, tempo %d, total %d" % (a, b, nt, len(out)))


main()

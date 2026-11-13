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

And 'V input output' lines for p256_verify_precompile (EIP-7951 P256VERIFY,
no low-s rule; output "-" when empty): go-ethereum's p256Verify.json and the
EIP's assets/eip-7951/test-vectors.json (downloaded as data), Wycheproof
P1363 and DER with high s valid, random signatures with high s, wrong input
lengths, the (0, 0) infinity key and R' = infinity. Expected outputs come from
a pure-Python EIP-7951 reference (eip7951 below), cross-checked against the
JSON vectors and against OpenSSL.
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


def ec_add(p1, p2):
    if p1 is None:
        return p2
    if p2 is None:
        return p1
    (x1, y1), (x2, y2) = p1, p2
    if x1 == x2:
        if (y1 + y2) % P == 0:
            return None
        l = (3 * x1 * x1 - 3) * pow(2 * y1, -1, P) % P
    else:
        l = (y2 - y1) * pow(x2 - x1, -1, P) % P
    x3 = (l * l - x1 - x2) % P
    return (x3, (l * (x1 - x3) - y1) % P)


def ec_mul(k, pt):
    acc = None
    while k:
        if k & 1:
            acc = ec_add(acc, pt)
        pt = ec_add(pt, pt)
        k >>= 1
    return acc


B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296,
     0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)


def eip7951_ref(inp):
    """EIP-7951 P256VERIFY in pure Python, step by step as the EIP's
    pseudocode: output bytes (b'' on failure). Slow; cross-checks eip7951."""
    if len(inp) != 160:
        return b""
    h, r, s, x, y = (int.from_bytes(inp[i:i + 32], "big") for i in range(0, 160, 32))
    if not (0 < r < N and 0 < s < N):
        return b""
    if not (x < P and y < P):
        return b""
    if (y * y - (x * x * x - 3 * x + B)) % P != 0 or (x, y) == (0, 0):
        return b""
    w = pow(s, -1, N)
    R = ec_add(ec_mul(h * w % N, G), ec_mul(r * w % N, (x, y)))
    if R is None or R[0] % N != r:
        return b""
    return (1).to_bytes(32, "big")


def eip7951(inp):
    """EIP-7951 P256VERIFY: the EIP's input checks, then OpenSSL's ECDSA
    verification of the prehashed digest (which accepts high s, rejects
    R' = infinity and compares x(R') mod n with r)."""
    if len(inp) != 160:
        return b""
    h, r, s, x, y = (int.from_bytes(inp[i:i + 32], "big") for i in range(0, 160, 32))
    if not (0 < r < N and 0 < s < N) or not (x < P and y < P):
        return b""
    try:
        pub = ec.EllipticCurvePublicNumbers(x, y, ec.SECP256R1()).public_key()
    except ValueError:
        return b""
    try:
        pub.verify(utils.encode_dss_signature(r, s), inp[:32],
                   ec.ECDSA(utils.Prehashed(hashes.SHA256())))
        return (1).to_bytes(32, "big")
    except InvalidSignature:
        return b""


NREF = [0]


def vline(inp, exp=None):
    if exp is None:
        exp = eip7951(inp)
    NREF[0] += 1
    if NREF[0] % 16 == 1:
        assert eip7951_ref(inp) == exp, inp.hex()
    return "V %s %s" % (inp.hex() or "-", exp.hex() or "-")


def be(v):
    return v.to_bytes(32, "big")


def precompile(out, rng):
    counts = {}
    seen = set()
    for name in ("geth_p256Verify.json", "eip7951_test_vectors.json"):
        k = 0
        for t in json.load(open(os.path.join(HERE, name))):
            inp, exp = bytes.fromhex(t["Input"]), bytes.fromhex(t["Expected"])
            assert eip7951(inp) == exp, (name, t["Name"])
            if inp in seen:
                continue
            seen.add(inp)
            out.append(vline(inp, exp))
            k += 1
        counts[name] = k
    # Wycheproof without the low-s rule.
    k = 0
    for name, der in (("wycheproof_ecdsa_secp256r1_sha256_p1363_test.json", False),
                      ("wycheproof_ecdsa_secp256r1_sha256_test.json", True)):
        for g in json.load(open(os.path.join(HERE, name)))["testGroups"]:
            x, y = int(g["publicKey"]["wx"], 16), int(g["publicKey"]["wy"], 16)
            if x >= 2**256 or y >= 2**256:
                continue
            for t in g["tests"]:
                sig = bytes.fromhex(t["sig"])
                if der:
                    try:
                        r, s = utils.decode_dss_signature(sig)
                    except Exception:
                        continue
                else:
                    if len(sig) != 64:
                        continue
                    r, s = int.from_bytes(sig[:32], "big"), int.from_bytes(sig[32:], "big")
                if r < 0 or s < 0 or r >= 2**256 or s >= 2**256:
                    continue
                d = hashlib.sha256(bytes.fromhex(t["msg"])).digest()
                inp = d + be(r) + be(s) + be(x) + be(y)
                exp = eip7951(inp)
                if t["result"] == "valid":
                    assert exp, ("wycheproof valid rejected", name, t["tcId"])
                if t["result"] == "invalid" and not der:
                    assert not exp, ("wycheproof invalid accepted", name, t["tcId"])
                if inp in seen:
                    continue
                seen.add(inp)
                out.append(vline(inp, exp))
                k += 1
    counts["wycheproof"] = k
    # Random: high s is valid here; OpenSSL agrees.
    k = 0
    for i in range(60):
        key = ec.derive_private_key(rng.randrange(1, N), ec.SECP256R1())
        pn = key.public_key().public_numbers()
        d = rng.randbytes(32)
        r, s = utils.decode_dss_signature(key.sign(d, ec.ECDSA(utils.Prehashed(hashes.SHA256()))))
        for ss in (s, N - s):
            inp = d + be(r) + be(ss) + be(pn.x) + be(pn.y)
            assert eip7951(inp) == be(1)
            out.append(vline(inp))
            k += 1
        inp = d + be(r) + be(s) + be(pn.x) + be(pn.y)
        v = i % 6
        if v == 0:
            out.append(vline(inp[:159]))
            out.append(vline(inp + b"\x00"))
        elif v == 1:
            out.append(vline(inp + bytes(32)))
            out.append(vline(b""))
        elif v == 2:
            out.append(vline(d + be(r) + be(s) + bytes(64)))   # infinity key
        elif v == 3:
            out.append(vline(d + be(r) + be(s) + be(pn.x) + be(pn.y + P if pn.y + P < 2**256 else pn.y)))
        elif v == 4:
            out.append(vline(d + be(r + N if r + N < 2**256 else N) + be(s) + be(pn.x) + be(pn.y)))
        else:
            out.append(vline(d + be(r) + be(s) + be(pn.x) + be(P - pn.y)))
        k += 2 if v < 2 else 1
    # R' = infinity: Q = q G and h = -r q (mod n) make h w G + r w Q = 0.
    for i in range(8):
        q = rng.randrange(1, N)
        Q = ec_mul(q, G)
        r = rng.randrange(1, N)
        s = rng.randrange(1, N)
        h = (-r * q) % N
        inp = be(h) + be(r) + be(s) + be(Q[0]) + be(Q[1])
        assert eip7951(inp) == b"" and eip7951_ref(inp) == b""
        out.append(vline(inp))
        k += 1
    counts["random"] = k
    return counts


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
    pc = precompile(out, rng)
    with open(path, "w") as f:
        f.write("\n".join(out) + "\n")
    print("wycheproof p1363 %d der %d, tempo %d, precompile %s, total %d" % (a, b, nt, pc, len(out)))


main()

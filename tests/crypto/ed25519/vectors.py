#!/usr/bin/env python3
# Vector generator for Ed25519 (test data only). Usage: vectors.py OUT [NRANDOM] [SEED]
# Writes OUT/in.txt and OUT/expected.txt (parallel lines):
#   p SK -> PK ; s SK MSG -> "PK SIG" ; v PK SIG MSG -> ok|bad   ('-' = empty msg)
# Verdict rule: commonware-cryptography / ed25519-consensus (ZIP215).
import hashlib, json, os, random, re, sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey
from cryptography.hazmat.primitives import serialization
from cryptography.exceptions import InvalidSignature

HERE = os.path.dirname(os.path.abspath(__file__))
P = 2**255 - 19
Lq = 2**252 + 27742317777372353535851937790883648493
D = (-121665 * pow(121666, P - 2, P)) % P
I = pow(2, (P - 1) // 4, P)
GY = 4 * pow(5, P - 2, P) % P

def recover_x(y, sign):
    u = (y * y - 1) % P
    v = (D * y * y + 1) % P
    x = u * pow(v, 3, P) * pow(u * pow(v, 7, P), (P - 5) // 8, P) % P
    if v * x * x % P == u:
        pass
    elif v * x * x % P == (-u) % P:
        x = x * I % P
    else:
        return None
    if x & 1:
        x = P - x  # dalek sqrt_ratio_i returns the non-negative (even) root
    if sign:
        x = (-x) % P  # x == 0 stays 0 (accepted)
    return x

def decompress(b):
    n = int.from_bytes(b, "little")
    sign = n >> 255
    y = (n & ((1 << 255) - 1)) % P  # non-canonical y accepted
    x = recover_x(y, sign)
    if x is None:
        return None
    return (x, y, 1, x * y % P)

def add(p, q):
    A = (p[1] - p[0]) * (q[1] - q[0]) % P
    B = (p[1] + p[0]) * (q[1] + q[0]) % P
    C = 2 * p[3] * q[3] * D % P
    DD = 2 * p[2] * q[2] % P
    E, F, G, H = B - A, DD - C, DD + C, B + A
    return (E * F % P, G * H % P, F * G % P, E * H % P)

def neg(p):
    return ((-p[0]) % P, p[1], p[2], (-p[3]) % P)

def mul(s, p):
    r = (0, 1, 1, 0)
    while s:
        if s & 1:
            r = add(r, p)
        p = add(p, p)
        s >>= 1
    return r

_bx = recover_x(GY, 0)
B = (_bx, GY, 1, _bx * GY % P)
# base point x is the even root (sign bit 0 in standard encoding)
def is_identity(p):
    return p[0] % P == 0 and (p[1] - p[2]) % P == 0

def zip215_verify(pk, sig, msg):
    if len(pk) != 32 or len(sig) != 64:
        return False
    A = decompress(pk)
    R = decompress(sig[:32])
    if A is None or R is None:
        return False
    s = int.from_bytes(sig[32:], "little")
    if s >= Lq:
        return False
    k = int.from_bytes(hashlib.sha512(sig[:32] + pk + msg).digest(), "little") % Lq
    t = add(add(mul(s, B), neg(R)), neg(mul(k, A)))
    for _ in range(3):
        t = add(t, t)
    return is_identity(t)

def pk_of(sk):
    return Ed25519PrivateKey.from_private_bytes(sk).public_key().public_bytes(
        serialization.Encoding.Raw, serialization.PublicFormat.Raw)

def cry_verify(pk, sig, msg):
    try:
        Ed25519PublicKey.from_public_bytes(pk).verify(sig, msg)
        return True
    except (InvalidSignature, ValueError):
        return False

def hx(b):
    return b.hex() if b else "-"
def unhx(s):
    return b"" if s == "-" else bytes.fromhex(s)

def fetch(name, url):
    path = os.path.join(HERE, name)
    assert os.path.exists(path), "missing data file %s (from %s)" % (path, url)
    return path

# sanity: base point encoding
assert B[0] == 15112221349535400772501151409588531511454012693041857206046113283949847762202

def main():
    out = sys.argv[1]
    nrand = int(sys.argv[2]) if len(sys.argv) > 2 else 64
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    small = nrand <= 8
    rng = random.Random(seed)
    lines = []  # (input, expected)
    cnt = {}
    def emit(cat, inp, exp):
        lines.append((inp, exp)); cnt[cat] = cnt.get(cat, 0) + 1
    def emit_v(cat, pk, sig, msg, want=None):
        assert len(pk) == 32 and len(sig) == 64
        got = zip215_verify(pk, sig, msg)
        if want is not None:
            assert got == want, (cat, pk.hex(), sig.hex())
        emit(cat, "v %s %s %s" % (pk.hex(), sig.hex(), hx(msg)), "ok" if got else "bad")
        return got

    # RFC 8032
    rfc = []
    for l in open(os.path.join(HERE, "rfc8032.txt")):
        sk, pk, msg, sig = l.split()
        rfc.append((bytes.fromhex(sk), bytes.fromhex(pk), unhx(msg), bytes.fromhex(sig)))
    for sk, pk, msg, sig in rfc:
        assert pk_of(sk) == pk
        assert Ed25519PrivateKey.from_private_bytes(sk).sign(msg) == sig
        assert cry_verify(pk, sig, msg) and zip215_verify(pk, sig, msg)
        emit("rfc_p", "p " + sk.hex(), pk.hex())
        emit("rfc_s", "s %s %s" % (sk.hex(), hx(msg)), "%s %s" % (pk.hex(), sig.hex()))
        emit_v("rfc_v", pk, sig, msg, True)
        tm = bytearray(msg or b"\x00"); tm[0] ^= 1
        if not msg: tm = bytearray(b"\x00")
        emit_v("rfc_v_tamper_msg", pk, sig, bytes(tm), False)
        ts = bytearray(sig); ts[5] ^= 0x10
        assert not cry_verify(pk, bytes(ts), msg)
        emit_v("rfc_v_tamper_sig", pk, bytes(ts), msg, False)

    # Wycheproof
    wp = json.load(open(fetch("ed25519_test.json", "https://raw.githubusercontent.com/C2SP/wycheproof/main/testvectors_v1/ed25519_test.json")))
    wtests = []; skipped = 0
    for g in wp["testGroups"]:
        pk = bytes.fromhex(g["publicKey"]["pk"])
        for t in g["tests"]:
            sig = bytes.fromhex(t["sig"])
            if len(pk) != 32 or len(sig) != 64:
                skipped += 1; continue
            wtests.append((t, pk, sig, bytes.fromhex(t["msg"])))
    diffs = {}; ndiff = 0
    for t, pk, sig, msg in wtests:
        got = zip215_verify(pk, sig, msg)
        if got != (t["result"] == "valid") and not (t["result"] == "acceptable" and got):
            ndiff += 1
            key = "%s->%s %s" % (t["result"], "ok" if got else "bad", ",".join(t["flags"]))
            diffs.setdefault(key, []).append(t["tcId"])
    summ = "wycheproof: %d tests (%d skipped bad length), %d ZIP215 diffs: %s" % (
        len(wtests), skipped, ndiff,
        "; ".join("%s x%d [tc %s]" % (k, len(v), ",".join(map(str, v[:6]))) for k, v in sorted(diffs.items())))
    print(summ, file=sys.stderr)
    for i, (t, pk, sig, msg) in enumerate(wtests):
        if small and i % 4:
            continue
        emit_v("wycheproof_v", pk, sig, msg)

    # speccheck
    sc = json.load(open(fetch("speccheck_cases.json", "https://raw.githubusercontent.com/novifinancial/ed25519-speccheck/main/cases.json")))
    verdicts = []
    for c in sc:
        verdicts.append(emit_v("speccheck_v", bytes.fromhex(c["pub_key"]), bytes.fromhex(c["signature"]), bytes.fromhex(c["message"])))
    vs = "".join("V" if v else "X" for v in verdicts)
    # The 'Zebra' (ed25519-zebra / ed25519-consensus, ZIP215) row of the
    # speccheck README's results table, pinned so the generator needs no network.
    zebra = "VVVVVVXXXVVV"
    assert vs == zebra, (vs, zebra)
    print("speccheck: " + ", ".join("%d:%s" % (i, "ok" if v else "bad") for i, v in enumerate(verdicts)), file=sys.stderr)

    # random
    for i in range(nrand):
        sk = bytes(rng.getrandbits(8) for _ in range(32))
        msg = bytes(rng.getrandbits(8) for _ in range(rng.randrange(0, 301)))
        priv = Ed25519PrivateKey.from_private_bytes(sk)
        pk = pk_of(sk); sig = priv.sign(msg)
        emit("rand_p", "p " + sk.hex(), pk.hex())
        emit("rand_s", "s %s %s" % (sk.hex(), hx(msg)), "%s %s" % (pk.hex(), sig.hex()))
        assert cry_verify(pk, sig, msg)
        emit_v("rand_v_ok", pk, sig, msg, True)
        # bitflip in sig or msg
        if msg and rng.random() < 0.5:
            bm = bytearray(msg); j = rng.randrange(len(bm) * 8); bm[j // 8] ^= 1 << (j % 8)
            bsig, bmsg = sig, bytes(bm)
        else:
            bs = bytearray(sig); j = rng.randrange(512); bs[j // 8] ^= 1 << (j % 8)
            bsig, bmsg = bytes(bs), msg
        assert cry_verify(pk, bsig, bmsg) == zip215_verify(pk, bsig, bmsg)
        emit_v("rand_v_bad", pk, bsig, bmsg, False)

    # edge lines
    sk = bytes(rng.getrandbits(8) for _ in range(32)); pk = pk_of(sk)
    msg = b"edge case message"
    sig = Ed25519PrivateKey.from_private_bytes(sk).sign(msg)
    Rb = sig[:32]
    le = lambda n: n.to_bytes(32, "little")
    emit_v("edge_s_eq_l", pk, Rb + le(Lq), msg, False)
    emit_v("edge_s_eq_l_plus_valid_s", pk, Rb + le(int.from_bytes(sig[32:], "little") + Lq), msg, False)
    emit_v("edge_s_lm1", pk, Rb + le(Lq - 1), msg)
    emit_v("edge_s_ge_2_253", pk, Rb + b"\xff" * 32, msg, False)
    ident_neg = bytes([1]) + bytes(30) + b"\x80"
    ident = bytes([1]) + bytes(31)
    emit_v("edge_A_identity_sign", ident_neg, sig, msg)
    emit_v("edge_A_identity_sign", ident_neg, ident_neg + bytes(32), msg, True)  # R=A=identity, s=0
    emit_v("edge_A_identity", ident, ident + bytes(32), msg, True)
    emit_v("edge_A_identity", ident, ident + bytes(32), b"", True)
    # non-canonical y = p+1 (decodes as y=1 -> identity); y=p+1 fits in 255 bits
    nc = le(P + 1)
    emit_v("edge_noncanon_A", nc, ident + bytes(32), msg, True)
    emit_v("edge_noncanon_R", pk, nc + bytes(32), msg)
    emit_v("edge_noncanon_AR", nc, nc + bytes(32), msg, True)
    # non-canonical y = p+0..? y=p (decodes y=0, order 4)
    emit_v("edge_noncanon_y_p", le(P), ident + bytes(32), msg)
    # R not on curve
    y = 2
    while recover_x(y, 0) is not None:
        y += 1
    bad_r = le(y)
    emit_v("edge_R_not_on_curve", pk, bad_r + sig[32:], msg, False)
    y = 2
    while recover_x(y, 0) is not None:
        y += 1
    emit_v("edge_A_not_on_curve", le(y), sig, msg, False)
    emit_v("edge_zero_sig", pk, bytes(64), msg, False)
    emit_v("edge_zero_sig", pk, bytes(64), b"", False)

    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "in.txt"), "w") as f, open(os.path.join(out, "expected.txt"), "w") as g:
        for a, b in lines:
            f.write(a + "\n"); g.write(b + "\n")
    print(len(lines))
    print("counts: " + ", ".join("%s=%d" % kv for kv in sorted(cnt.items())), file=sys.stderr)
    nok = sum(1 for _, e in lines if e == "ok")
    print("ok=%d bad=%d" % (nok, sum(1 for _, e in lines if e == "bad")), file=sys.stderr)

main()

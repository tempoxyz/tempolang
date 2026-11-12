#!/usr/bin/env python3
# Vector generator for the BLS12-381 tl0 driver (oracle: py_ecc
# optimized_bls12_381). Writes one "op tok ..." line per vector to stdout.
# Usage: vectors.py <stage> <count> [seed]
import sys, random
from py_ecc.optimized_bls12_381 import FQ, FQ2, FQ12, field_modulus as p

def h(v): return '%x' % int(v)

def to_tower(f):  # py_ecc FQ12 (basis w^m) -> 12 Fp in tower slot order
    c = [int(x) for x in f.coeffs]
    g = [((c[k] + c[k + 6]) % p, c[k + 6] % p) for k in range(6)]
    out = []
    for j in range(2):
        for i in range(3):
            out += list(g[2 * i + j])
    return out

def from_tower(t):
    g = {}
    for j in range(2):
        for i in range(3):
            s = 6 * j + 2 * i
            g[2 * i + j] = (t[s], t[s + 1])
    c = [0] * 12
    for k in range(6):
        x, y = g[k]
        c[k] = (x - y) % p
        c[k + 6] = y
    return FQ12(c)

def rnd(): return random.randrange(p)
def rnd12(): return [rnd() for _ in range(12)]
def rnd6(): # Fp6 = coefficients of w^0, w^2, w^4 (j = 0)
    return [rnd() for _ in range(6)] + [0] * 6
def line(op, toks): return '%x ' % op + ' '.join(h(t) for t in toks)

def fp_vectors(n):
    L = []
    edge = [0, 1, 2, p - 1, p - 2, (p - 1) // 2, 1 << 380, (1 << 381) % p]
    for i in range(n):
        a = edge[i] if i < len(edge) else rnd()
        b = edge[-1 - i] if i < len(edge) else rnd()
        L.append(line(1, [a, b, (a + b) % p]))
        L.append(line(2, [a, b, (a - b) % p]))
        L.append(line(3, [a, b, a * b % p]))
        if a: L.append(line(4, [a, pow(a, p - 2, p)]))
        L.append(line(5, [a, pow(a, (p + 1) // 4, p)]))
        x, y, z, t = rnd(), rnd(), rnd(), rnd()
        A, B = FQ2([x, y]), FQ2([z, t])
        C = A * B
        L.append(line(6, [x, y, z, t] + [int(v) for v in C.coeffs]))
        L.append(line(7, [x, y] + [int(v) for v in A.inv().coeffs]))
        L.append(line(8, [x, y] + [int(v) for v in (A * A).coeffs]))
    return L

def tower_vectors(n):
    L = []
    for i in range(n):
        a, b = rnd6(), rnd6()
        c = to_tower(from_tower(a) * from_tower(b))
        L.append(line(9, a[:6] + b[:6] + c[:6]))
        c = to_tower(from_tower(a).inv())
        L.append(line(10, a[:6] + c[:6]))
        a, b = rnd12(), rnd12()
        A, B = from_tower(a), from_tower(b)
        L.append(line(11, a + b + to_tower(A * B)))
        L.append(line(12, a + to_tower(A * A)))
        L.append(line(13, a + to_tower(A.inv())))
        L.append(line(14, a + to_tower(A ** p)))
        if i < 3:
            L.append(line(15, a + to_tower(A ** (p * p))))
            L.append(line(16, a + to_tower(A ** (p ** 3))))
    return L

STAGES = {'fp': fp_vectors, 'tower': tower_vectors}

# ---- curve stage ----
from py_ecc.optimized_bls12_381 import (G1, G2, add, double, multiply, neg,
    normalize, is_inf, curve_order as r, b, b2, is_on_curve)
from py_ecc.bls.point_compression import (compress_G1, decompress_G1,
    compress_G2, decompress_G2, modular_squareroot_in_FQ2)

def aff1(P):
    if is_inf(P): return [0, 0, 1]
    x, y = normalize(P); return [int(x), int(y), 0]
def aff2(P):
    if is_inf(P): return [0, 0, 0, 0, 1]
    x, y = normalize(P)
    return [int(x.coeffs[0]), int(x.coeffs[1]), int(y.coeffs[0]), int(y.coeffs[1]), 0]
def rnd_pt(G): return multiply(G, random.randrange(1, r))

def off_subgroup_g1():
    while True:
        x = FQ(rnd()); y2 = x ** 3 + b
        y = y2 ** ((p + 1) // 4)
        if y * y == y2: return (x, y, FQ.one())
def off_subgroup_g2():
    while True:
        x = FQ2([rnd(), rnd()]); y = modular_squareroot_in_FQ2(x ** 3 + b2)
        if y is not None: return (x, y, FQ2.one())

def curve_vectors(n):
    L = []
    for i in range(n):
        P, Q = rnd_pt(G1), rnd_pt(G1)
        k = random.randrange(r) if i else 0
        cases = [(P, Q), (P, P), (P, neg(P))] if i < 2 else [(P, Q)]
        for A, B in cases:
            L.append(line(17, aff1(A)[:2] + aff1(B)[:2] + aff1(add(A, B))))
        L.append(line(18, aff1(P)[:2] + aff1(double(P))))
        L.append(line(19, aff1(P)[:2] + [k] + aff1(multiply(P, k))))
        P, Q = rnd_pt(G2), rnd_pt(G2)
        cases = [(P, Q), (P, P), (P, neg(P))] if i < 2 else [(P, Q)]
        for A, B in cases:
            L.append(line(20, aff2(A)[:4] + aff2(B)[:4] + aff2(add(A, B))))
        L.append(line(21, aff2(P)[:4] + aff2(double(P))))
        if i < 4:
            L.append(line(22, aff2(P)[:4] + [k] + aff2(multiply(P, k))))
        # compression
        P1 = rnd_pt(G1) if i else multiply(G1, 0)
        z = compress_G1(P1)
        L.append(line(23, [z, 2 if is_inf(P1) else 1] + aff1(P1)[:2]))
        L.append(line(24, aff1(P1) + [z]))
        P2 = rnd_pt(G2) if i else multiply(G2, 0)
        z1, z2 = compress_G2(P2)
        L.append(line(25, [z1, z2, 2 if is_inf(P2) else 1] + aff2(P2)[:4]))
        L.append(line(26, aff2(P2) + [z1, z2]))
        # invalid encodings: x not on curve, no compression flag
        x = rnd()
        ok = pow(x ** 3 + 4, (p - 1) // 2, p) == 1
        if not ok:
            L.append(line(23, [x | (1 << 383), 0, 0, 0]))
        L.append(line(23, [z & ((1 << 383) - 1) if not is_inf(P1) else 0, 0, 0, 0]))
        if i < 3:
            L.append(line(27, aff1(P1 if not is_inf(P1) else G1)[:2] + [1]))
            L.append(line(27, aff1(off_subgroup_g1())[:2] + [0]))
            L.append(line(28, aff2(rnd_pt(G2))[:4] + [1]))
            L.append(line(28, aff2(off_subgroup_g2())[:4] + [0]))
    return L
STAGES['curve'] = curve_vectors

# ---- pairing stage ----
from py_ecc.optimized_bls12_381 import pairing as _pairing
from py_ecc.bls.hash_to_curve import hash_to_G1
from py_ecc.bls.hash import sha256 as _sha256_unused
import hashlib
DST = b'BLS_SIG_BLS12381G1_XMD:SHA-256_SSWU_RO_NUL_'

def pairing_vectors(n):
    L = []
    for i in range(n):
        P, Q = rnd_pt(G1), rnd_pt(G2)
        if i == 0: P, Q = G1, G2
        e = _pairing(Q, P)
        L.append(line(29, aff1(P)[:2] + aff2(Q)[:4] + to_tower(e)))
        a, b = random.randrange(1, r), random.randrange(1, r)
        L.append(line(30, aff1(P)[:2] + aff2(Q)[:4] + [a, b, a * b % r]))
        # MinSig: pk = sk g2 (G2), sig = sk H(m) (G1)
        sk = random.randrange(1, r)
        msg = b'tempo block %d' % i
        Hm = hash_to_G1(msg, DST, hashlib.sha256)
        sig = multiply(Hm, sk); pk = multiply(G2, sk)
        zs = compress_G1(sig); z1, z2 = compress_G2(pk)
        L.append(line(31, [zs, z1, z2] + aff1(Hm)[:2] + [1]))
        H2 = hash_to_G1(msg + b'!', DST, hashlib.sha256)
        L.append(line(31, [zs, z1, z2] + aff1(H2)[:2] + [0]))
        # signature not in G1's subgroup (on the curve, wrong order)
        if i == 0:
            bad = compress_G1(off_subgroup_g1())
            L.append(line(31, [bad, z1, z2] + aff1(Hm)[:2] + [0]))
    return L
STAGES['pairing'] = pairing_vectors


# ---- hash_to_G1 / message-level MinSig / Fr / threshold stages ----
from py_ecc.bls.hash import expand_message_xmd as _xmd
from py_ecc.bls.hash_to_curve import hash_to_field_FQ
DST_POP = b'BLS_SIG_BLS12381G1_XMD:SHA-256_SSWU_RO_POP_'  # commonware MinSig MESSAGE
def bx(b): return '#' + b.hex()
def rmsg(): return bytes(random.randrange(256) for _ in range(random.choice([0, 1, 31, 32, 64, 100, 300])))
def bline(op, bts, toks): return '%x ' % op + ' '.join([bx(b) for b in bts] + [h(t) for t in toks])

def h2c_vectors(n):
    L = []
    for i in range(n):
        m = rmsg(); dst = DST_POP if i % 2 else b'QUUX-V01-CS02-with-BLS12381G1_XMD:SHA-256_SSWU_RO_'
        for ln in (32, 128):
            L.append('50 %s %s %x %s' % (bx(m), bx(dst), ln, bx(_xmd(m, dst, ln, hashlib.sha256))))
        u = hash_to_field_FQ(m, 2, dst, hashlib.sha256)
        L.append(bline(0x51, [m, dst], [int(u[0]), int(u[1])]))
        L.append(bline(0x52, [m, dst], aff1(hash_to_G1(m, dst, hashlib.sha256))[:2]))
    return L
STAGES['h2c'] = h2c_vectors

def union_unique(ns, msg):
    v, out = len(ns), b''
    while v >= 128:
        out += bytes([(v & 127) | 128]); v >>= 7
    return out + bytes([v]) + ns + msg

def minsig_vectors(n):
    L = []
    for i in range(n):
        sk = random.randrange(1, r)
        z1, z2 = compress_G2(multiply(G2, sk))
        m = rmsg()
        zs = compress_G1(multiply(hash_to_G1(m, DST_POP, hashlib.sha256), sk))
        L.append(bline(0x54, [m], [zs, z1, z2, 1]))
        L.append(bline(0x54, [m + b'x'], [zs, z1, z2, 0]))
        if i == 0:
            # a NUL-DST signature must not verify under commonware's POP DST
            sn = compress_G1(multiply(hash_to_G1(m, DST, hashlib.sha256), sk))
            L.append(bline(0x54, [m], [sn, z1, z2, 0]))
            # the identity signature is rejected
            L.append(bline(0x54, [m], [0xc0 << 376, z1, z2, 0]))
        ns = [b'', b'_COMMONWARE_CONSENSUS_SIMPLEX_', b'n' * 200][i % 3]
        zs = compress_G1(multiply(hash_to_G1(union_unique(ns, m), DST_POP, hashlib.sha256), sk))
        L.append(bline(0x55, [ns, m], [zs, z1, z2, 1]))
        L.append(bline(0x55, [ns + b'.', m], [zs, z1, z2, 0]))
    return L
STAGES['minsig'] = minsig_vectors

def fr_vectors(n):
    L = []
    edge = [1, 2, r - 1, r - 2, (r - 1) // 2, 1 << 254, 0]
    for i in range(n):
        a = edge[i] if i < len(edge) else random.randrange(1, r)
        b = edge[-1 - i] if i < len(edge) else random.randrange(r)
        L.append(line(0x56, [a, b, a * b % r, (a + b) % r, (a - b) % r, pow(a, r - 2, r)]))
    return L
STAGES['fr'] = fr_vectors

def threshold_vectors(n):
    L = []
    for i in range(n):
        nn = [4, 7, 10, 3][i % 4]; t = [3, 5, 7, 1][i % 4]
        coef = [random.randrange(r) for _ in range(t)]
        f = lambda x: sum(c * pow(x, k, r) for k, c in enumerate(coef)) % r
        m = b'tempo threshold %d' % i
        Hm = hash_to_G1(m, DST_POP, hashlib.sha256)
        idx = random.sample(range(nn), t)
        parts = [compress_G1(multiply(Hm, f(j + 1))) for j in idx]
        want = compress_G1(multiply(Hm, coef[0]))
        L.append(line(0x57, [t] + idx + parts + [want, 1]))
        # the recovered signature verifies under the group key f(0) g2
        z1, z2 = compress_G2(multiply(G2, coef[0]))
        L.append(bline(0x54, [m], [want, z1, z2, 1]))
        if i == 0 and t > 1:
            L.append(line(0x57, [t] + [idx[0]] * t + parts + [0, 0]))  # repeated index
            bad = list(parts); bad[0] = compress_G1(off_subgroup_g1())
            L.append(line(0x57, [t] + idx + bad + [0, 0]))  # partial outside G1
    return L
STAGES['threshold'] = threshold_vectors


if __name__ == '__main__':
    stage = sys.argv[1]; n = int(sys.argv[2])
    random.seed(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    L = STAGES[stage](n)
    print('\n'.join(L))

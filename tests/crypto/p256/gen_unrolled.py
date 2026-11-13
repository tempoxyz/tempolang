#!/usr/bin/env python3
"""Generates the straight-line code of src-tl/crypto/p256.tl between the
'// BEGIN GENERATED' and '// END GENERATED' markers and rewrites the file in
place: the Fp multiply and square (32-bit limbs in u64 locals, products split
into low/high column sums, then NIST/Solinas reduction for
p = 2^256 - 2^224 + 2^192 + 2^96 - 1 with signed carries), the unrolled
Montgomery multiplication mod n (CIOS, R = 2^256) and the constant affine
table of odd multiples G, 3G, ..., 127G (window-8 wNAF of u1).
usage: gen_unrolled.py [path/to/p256.tl]"""
import os, sys

M = "P2_M32"
P = 2**256 - 2**224 + 2**192 + 2**96 - 1
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
B = 0x5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B
GX = 0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296
GY = 0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5
NINV = (-pow(N, -1, 2**32)) % 2**32
HERE = os.path.dirname(os.path.abspath(__file__))

# Solinas terms, least significant limb first (None = 0): result =
# s1 + 2 s2 + 2 s3 + s4 + s5 - s6 - s7 - s8 - s9 (mod p).
POS = [
    (1, [0, 1, 2, 3, 4, 5, 6, 7]),
    (2, [None, None, None, 11, 12, 13, 14, 15]),
    (2, [None, None, None, 12, 13, 14, 15, None]),
    (1, [8, 9, 10, None, None, None, 14, 15]),
    (1, [9, 10, 11, 13, 14, 15, 13, 8]),
]
NEG = [
    [11, 12, 13, None, None, None, 8, 10],
    [12, 13, 14, 15, None, None, 9, 11],
    [13, 14, 15, 8, 9, 10, None, 12],
    [14, 15, None, 9, 10, 11, None, 13],
]


def check_solinas():
    import random
    rng = random.Random(1)
    for _ in range(2000):
        x = rng.randrange(0, (P - 1) ** 2 + 1)
        c = [(x >> (32 * k)) & 0xffffffff for k in range(16)]
        tot = 0
        for j in range(8):
            v = 0
            for m, s in POS:
                if s[j] is not None:
                    v += m * c[s[j]]
            for s in NEG:
                if s[j] is not None:
                    v -= c[s[j]]
            tot += v << (32 * j)
        assert tot % P == x % P


def limbs(v):
    return [(v >> (32 * i)) & 0xffffffff for i in range(8)]


def fold_tail():
    """r0..r7 and the signed top carry cy -> d, fully reduced; closes the fn."""
    o = []
    # Fold the signed top carry t: t * 2^256 = t * (2^224 - 2^192 - 2^96 + 1).
    o.append("    let t = cy;")
    o.append("    while t != 0 fuel 4 {")
    for j in range(8):
        src = "r%d" % j if j == 0 else "wadd(r%d, cy)" % j
        if j == 0:
            expr = "wadd(r0, t)"
        elif j in (3, 6):
            expr = "wsub(%s, t)" % src
        elif j == 7:
            expr = "wadd(%s, t)" % src
        else:
            expr = src
        o.append("        v = %s;" % expr)
        o.append("        r%d = v & %s;" % (j, M))
        o.append("        cy = wsub(v >> 32, (v >> 63) << 32);")
    o.append("        t = cy;")
    o.append("    }")
    pl = limbs(P)
    o.append("    let w = 0;")
    for i in range(8):
        o.append("    v = wsub(wsub(r%d, %d), w);" % (i, pl[i]))
        o.append("    let e%d = v & %s;" % (i, M))
        o.append("    w = v >> 63;")
    o.append("    if w == 0 {")
    o += ["        p2f[d * 8 + %d] = e%d;" % (i, i) for i in range(8)]
    o.append("        return 0;")
    o.append("    }")
    o += ["    p2f[d * 8 + %d] = r%d;" % (i, i) for i in range(8)]
    o.append("    return 0;")
    o.append("}")
    return o


def faddsub(sub):
    pl = limbs(P)
    if sub:
        o = ["// d = a - b mod p (a, b < p).", "fn p2_fsub(d: u64, a: u64, b: u64) -> u64 {"]
    else:
        o = ["// d = a + b mod p (a, b < p).", "fn p2_fadd(d: u64, a: u64, b: u64) -> u64 {"]
    o.append("    let v = 0;")
    o.append("    let w = 0;")
    for i in range(8):
        if sub:
            o.append("    v = wsub(wsub(p2f[a * 8 + %d], p2f[b * 8 + %d]), w);" % (i, i))
            o.append("    let r%d = v & %s;" % (i, M))
            o.append("    w = v >> 63;")
        else:
            o.append("    v = p2f[a * 8 + %d] + p2f[b * 8 + %d] + w;" % (i, i))
            o.append("    let r%d = v & %s;" % (i, M))
            o.append("    w = v >> 32;")
    if sub:
        o.append("    if w == 0 {")
        o += ["        p2f[d * 8 + %d] = r%d;" % (i, i) for i in range(8)]
        o.append("        return 0;")
        o.append("    }")
        o.append("    v = r0 + %d;" % pl[0])
        o.append("    p2f[d * 8] = v & %s;" % M)
        for i in range(1, 8):
            o.append("    v = r%d + %d + (v >> 32);" % (i, pl[i]))
            o.append("    p2f[d * 8 + %d] = v & %s;" % (i, M))
        o.append("    return 0;")
    else:
        o.append("    let x = 0;")
        o.append("    let cy = 0;")
        for i in range(8):
            o.append("    x = wsub(wsub(r%d, %d), cy);" % (i, pl[i]))
            o.append("    let e%d = x & %s;" % (i, M))
            o.append("    cy = x >> 63;")
        o.append("    if w == 1 || cy == 0 {")
        o += ["        p2f[d * 8 + %d] = e%d;" % (i, i) for i in range(8)]
        o.append("        return 0;")
        o.append("    }")
        o += ["    p2f[d * 8 + %d] = r%d;" % (i, i) for i in range(8)]
        o.append("    return 0;")
    o.append("}")
    return o


def fmulk():
    o = ["// d = a * k mod p for a small k (k <= 2^16).", "fn p2_fmulk(d: u64, a: u64, k: u64) -> u64 {"]
    o.append("    let v = p2f[a * 8] * k;")
    o.append("    let r0 = v & %s;" % M)
    for i in range(1, 8):
        o.append("    v = p2f[a * 8 + %d] * k + (v >> 32);" % i)
        o.append("    let r%d = v & %s;" % (i, M))
    o.append("    let cy = v >> 32;")
    o += fold_tail()
    return o


def fmul(sq):
    name = "p2_fsqr(d: u64, a: u64)" if sq else "p2_fmul(d: u64, a: u64, b: u64)"
    o = ["// d = a * a mod p." if sq else "// d = a * b mod p (a, b < p).", "fn %s -> u64 {" % name]
    o += ["    let a%d = p2f[a * 8 + %d];" % (i, i) for i in range(8)]
    if not sq:
        o += ["    let b%d = p2f[b * 8 + %d];" % (i, i) for i in range(8)]
    # Column sums: l_k of the low halves and h_k of the high halves of the
    # products a_i b_j with i + j = k (resp. k - 1), each product computed in
    # the expression that needs it (no stores: the tl0 code generator keeps
    # expression temporaries on the stack, so stores dominate otherwise).
    def terms(k):
        t = []
        for i in range(8):
            j = k - i
            if 0 <= j < 8 and (not sq or i <= j):
                t.append((i, j))
        return t
    def col(k, half):
        parts = []
        for i, j in terms(k):
            prod = "a%d * %s%d" % (i, "a" if sq else "b", j)
            e = "(%s & %s)" % (prod, M) if half == "l" else "(%s >> 32)" % prod
            if sq and i != j:
                e = "(%s << 1)" % e
            parts.append(e)
        return " + ".join(parts) if parts else "0"
    o.append("    let v = %s;" % col(0, "l"))
    o.append("    let c0 = v & %s;" % M)
    for k in range(1, 16):
        o.append("    v = %s + %s + (v >> 32);" % (col(k, "l"), col(k - 1, "h")))
        o.append("    let c%d = v & %s;" % (k, M))
    # Solinas with signed carries (two's complement in u64).
    o.append("    let cy = 0;")
    for j in range(8):
        pos = []
        for m, s in POS:
            if s[j] is not None:
                pos += ["c%d" % s[j]] * m
        neg = ["c%d" % s[j] for s in NEG if s[j] is not None]
        o.append("    v = wadd(%s, cy);" % " + ".join(pos))
        for t in neg:
            o.append("    v = wsub(v, %s);" % t)
        o.append("    let r%d = v & %s;" % (j, M))
        o.append("    cy = wsub(v >> 32, (v >> 63) << 32);")
    o += fold_tail()
    return o


def nmont():
    """CIOS Montgomery mod n, fully unrolled (constants inline)."""
    nl = limbs(N)
    o = ["// d = a * b * 2^-256 mod n (a, b < n): CIOS Montgomery unrolled; each",
         "// step is x * y + t + c with 32-bit x, y, t, c, at most 2^64 - 1.",
         "fn p2_nmul(d: u64, a: u64, b: u64) -> u64 {"]
    o += ["    let a%d = p2f[a * 8 + %d];" % (i, i) for i in range(8)]
    o += ["    let t%d = 0;" % i for i in range(9)]
    o.append("    let v = 0;")
    o.append("    let bi = 0;")
    o.append("    let q = 0;")
    o.append("    let u = 0;")
    for i in range(8):
        o.append("    bi = p2f[b * 8 + %d];" % i)
        o.append("    v = t0 + a0 * bi;")
        o.append("    t0 = v & %s;" % M)
        for j in range(1, 8):
            o.append("    v = t%d + a%d * bi + (v >> 32);" % (j, j))
            o.append("    t%d = v & %s;" % (j, M))
        o.append("    v = t8 + (v >> 32);")
        o.append("    t8 = v & %s;" % M)
        o.append("    u = v >> 32;")
        o.append("    q = wmul(t0, %d) & %s;" % (NINV, M))
        o.append("    v = t0 + q * %d;" % nl[0])
        for j in range(1, 8):
            o.append("    v = t%d + q * %d + (v >> 32);" % (j, nl[j]))
            o.append("    t%d = v & %s;" % (j - 1, M))
        o.append("    v = t8 + (v >> 32);")
        o.append("    t7 = v & %s;" % M)
        o.append("    t8 = u + (v >> 32);")
    o.append("    let w = 0;")
    for i in range(8):
        o.append("    v = wsub(wsub(t%d, %d), w);" % (i, nl[i]))
        o.append("    let e%d = v & %s;" % (i, M))
        o.append("    w = v >> 63;")
    o.append("    if t8 == 1 || w == 0 {")
    o += ["        p2f[d * 8 + %d] = e%d;" % (i, i) for i in range(8)]
    o.append("        return 0;")
    o.append("    }")
    o += ["    p2f[d * 8 + %d] = t%d;" % (i, i) for i in range(8)]
    o.append("    return 0;")
    o.append("}")
    return o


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


def gtab():
    g = (GX, GY)
    assert (GY * GY - (GX ** 3 - 3 * GX + B)) % P == 0
    g2 = ec_add(g, g)
    o = ["// Affine odd multiples (2i + 1) G for i < 64: x at slot P2_GTAB + 2i,",
         "// y at P2_GTAB + 2i + 1 (plain, not Montgomery).",
         "fn p2_init_gtab() -> u64 {"]
    pt = g
    for i in range(64):
        for k, c in enumerate(pt):
            o.append("    p2_set(P2_GTAB + %d, %s);" % (2 * i + k, ", ".join("0x%08x" % l for l in limbs(c))))
        pt = ec_add(pt, g2)
    o.append("    return 0;")
    o.append("}")
    return o


def main():
    check_solinas()
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "../../../src-tl/crypto/p256.tl")
    src = open(path).read()
    a = src.index("// BEGIN GENERATED")
    b = src.index("// END GENERATED")
    gen = ["// BEGIN GENERATED by tests/crypto/p256/gen_unrolled.py: do not edit by hand.", ""]
    for part in (fmul(False), fmul(True), faddsub(False), faddsub(True), fmulk(), nmont(), gtab()):
        gen += part + [""]
    open(path, "w").write(src[:a] + "\n".join(gen) + src[b:])


main()

#!/usr/bin/env python3
"""Generates the radix-2^26 Montgomery field code and the inlined point
operations of src-tl/crypto/p256.tl between '// BEGIN GENERATED fe26' and
'// END GENERATED fe26', rewriting the file in place.

Representation: a field element is ten signed limbs (two's complement in
u64) of 26 bits, value sum l_i 2^(26 i), in Montgomery form x R mod p with
R = 2^260. Since p = 2^256 - 2^224 + 2^192 + 2^96 - 1 is -1 mod 2^26,
-p^-1 mod 2^26 = 1: column k's reduction digit is m_k = t_k & M26, and
m_k p adds -m_k at column k (cancelling its low bits), m_k << 18 at k + 3,
m_k << 10 at k + 7, -(m_k << 16) at k + 8 and m_k << 22 at k + 9. Products
and column sums use wmul / wadd / wsub and carries sar(t, 26), so limbs may
be negative (a subtraction is just limb-wise wsub).

Overflow proof: this script tracks an exact integer interval for every limb
and every intermediate column sum (products from the interval corners,
carries as floor division) and asserts each stays inside (-2^63, 2^63);
operands whose column sums would pass 2^62 are carry-normalized first.
Stored elements satisfy INV (limbs 0..8 in [0, 2^26), limb 9 in
[-2^25, 2^25]) and loads assume it. check() also runs every generated
formula on random and edge inputs through a Python emulation of the same
limb operations (64-bit wrapping, arithmetic shift) and compares with
integer arithmetic mod p.
usage: gen_fe26.py [path/to/p256.tl]"""
import os, random, sys

P = 2**256 - 2**224 + 2**192 + 2**96 - 1
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
GX = 0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296
GY = 0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5
R = 2**260
M = 2**26 - 1
GWIN = 8          # wNAF window of u1 on the constant G table
NG = 1 << (GWIN - 2)
LIM = 2**62
INV = [(0, M)] * 9 + [(-2**25, 2**25)]
HERE = os.path.dirname(os.path.abspath(__file__))


def limbs(x):
    return [(x >> (26 * i)) & M for i in range(10)]


def ival_mul(a, b):
    c = [a[0] * b[0], a[0] * b[1], a[1] * b[0], a[1] * b[1]]
    return (min(c), max(c))


def chk(iv, what):
    assert -2**63 < iv[0] and iv[1] < 2**63, (what, iv)
    return iv


class FE:
    def __init__(self, names, bnd, normed=False):
        self.n = names
        self.b = bnd
        self.normed = normed


class Gen:
    """Emits tl0 statements and records a parallel Python program (ops) for
    the emulation check."""

    def __init__(self):
        self.lines = []
        self.k = 0
        self.ops = []

    def fresh(self, p):
        self.k += 1
        return "%s%d" % (p, self.k)

    def emit(self, s, ind=1):
        self.lines.append("    " * ind + s)

    # op records: (dst, kind, args); kinds evaluated by emulate().
    def let(self, name, expr, op):
        self.emit("let %s = %s;" % (name, expr))
        self.ops.append((name,) + op)

    def set(self, name, expr, op):
        self.emit("%s = %s;" % (name, expr))
        self.ops.append((name,) + op)

    def load(self, base, idx):
        names = []
        for i in range(10):
            v = self.fresh("l")
            self.let(v, "p2g[%s + %d]" % (base, i), ("load", base, idx, i))
            names.append(v)
        return FE(names, list(INV), True)

    def store(self, base, a):
        a = self.fit(a)
        for i in range(10):
            self.emit("p2g[%s + %d] = %s;" % (base, i, a.n[i]))
            self.ops.append((None, "store", base, a.n[i], i))

    def fit(self, a):
        """Normalizes and folds a until it satisfies INV."""
        if not a.normed:
            a = self.norm(a)
        if not (a.b[9][0] >= INV[9][0] and a.b[9][1] <= INV[9][1]):
            a = self.norm(self.fold(a))
        for i in range(10):
            assert INV[i][0] <= a.b[i][0] and a.b[i][1] <= INV[i][1], (i, a.b[i])
        return a

    def norm(self, a):
        out, bnd = [], []
        t = self.fresh("t")
        c = self.fresh("c")
        self.let(t, a.n[0], ("mov", a.n[0]))
        tb = a.b[0]
        for i in range(9):
            if i > 0:
                self.set(t, "wadd(%s, %s)" % (a.n[i], c), ("add", a.n[i], c))
                tb = chk((a.b[i][0] + cb[0], a.b[i][1] + cb[1]), "norm")
            v = self.fresh("n")
            self.let(v, "%s & 67108863" % t, ("and", t))
            out.append(v)
            bnd.append((0, M) if tb[1] - tb[0] >= M or tb[0] < 0 else (tb[0] & M, tb[1] & M) if (tb[0] >> 26) == (tb[1] >> 26) else (0, M))
            if i == 0:
                self.let(c, "sar(%s, 26)" % t, ("sar", t))
            else:
                self.set(c, "sar(%s, 26)" % t, ("sar", t))
            cb = (tb[0] >> 26, tb[1] >> 26)
        v = self.fresh("n")
        self.let(v, "wadd(%s, %s)" % (a.n[9], c), ("add", a.n[9], c))
        out.append(v)
        bnd.append(chk((a.b[9][0] + cb[0], a.b[9][1] + cb[1]), "norm9"))
        return FE(out, bnd, True)

    def fold(self, a):
        # v - q p with q = floor(v / 2^256) (from limb 9): limb 9 keeps its
        # low 22 bits; + q at 0, - q << 18 at 3, - q << 10 at 7, + q << 16 at 8.
        q = self.fresh("q")
        self.let(q, "sar(%s, 22)" % a.n[9], ("sarn", a.n[9], 22))
        qb = (a.b[9][0] >> 22, a.b[9][1] >> 22)
        n = list(a.n)
        b = list(a.b)
        for i, sh, sg in [(0, 0, 1), (3, 18, -1), (7, 10, -1), (8, 16, 1)]:
            v = self.fresh("f")
            term = q if sh == 0 else "(%s << %d)" % (q, sh)
            if sg > 0:
                self.let(v, "wadd(%s, %s)" % (n[i], term), ("addsh", n[i], q, sh))
                b[i] = chk((b[i][0] + (qb[0] << sh), b[i][1] + (qb[1] << sh)), "fold")
            else:
                self.let(v, "wsub(%s, %s)" % (n[i], term), ("subsh", n[i], q, sh))
                b[i] = chk((b[i][0] - (qb[1] << sh), b[i][1] - (qb[0] << sh)), "fold")
            n[i] = v
        v = self.fresh("f")
        self.let(v, "%s & 4194303" % a.n[9], ("andk", a.n[9], 4194303))
        n[9] = v
        b[9] = (0, 4194303)
        return FE(n, b, False)

    def lin(self, a, b, sgn):
        out, bnd = [], []
        for i in range(10):
            v = self.fresh("s")
            if sgn > 0:
                self.let(v, "wadd(%s, %s)" % (a.n[i], b.n[i]), ("add", a.n[i], b.n[i]))
                bnd.append(chk((a.b[i][0] + b.b[i][0], a.b[i][1] + b.b[i][1]), "add"))
            else:
                self.let(v, "wsub(%s, %s)" % (a.n[i], b.n[i]), ("sub", a.n[i], b.n[i]))
                bnd.append(chk((a.b[i][0] - b.b[i][1], a.b[i][1] - b.b[i][0]), "sub"))
            out.append(v)
        return FE(out, bnd)

    def add(self, a, b):
        return self.lin(a, b, 1)

    def sub(self, a, b):
        return self.lin(a, b, -1)

    def small(self, a, k):
        out, bnd = [], []
        for i in range(10):
            v = self.fresh("s")
            self.let(v, "wmul(%s, %d)" % (a.n[i], k), ("mulk", a.n[i], k))
            bnd.append(chk((a.b[i][0] * k, a.b[i][1] * k), "small"))
            out.append(v)
        return FE(out, bnd)

    def negate_inplace(self, a):
        for i in range(10):
            self.emit("%s = wsub(0, %s);" % (a.n[i], a.n[i]), 2)
        a.b = [(-hi, -lo) for lo, hi in a.b]
        # bounds: the caller merges with the unnegated bounds

    def colmax(self, a, b):
        worst = 0
        for k in range(19):
            lo = hi = 0
            for i in range(10):
                j = k - i
                if 0 <= j < 10:
                    iv = ival_mul(a.b[i], b.b[j])
                    lo += iv[0]
                    hi += iv[1]
            worst = max(worst, -lo, hi)
        return worst

    def mul(self, a, b, sq=False):
        if self.colmax(a, b) >= LIM:
            if not a.normed:
                a = self.norm(a)
            if sq:
                b = a
            elif not b.normed:
                b = self.norm(b)
        assert self.colmax(a, b) < LIM
        if sq:
            d = [None] * 10
            db = [None] * 10
            for j in range(1, 10):
                v = self.fresh("d")
                self.let(v, "wadd(%s, %s)" % (a.n[j], a.n[j]), ("add", a.n[j], a.n[j]))
                d[j] = v
                db[j] = (2 * a.b[j][0], 2 * a.b[j][1])
        t = self.fresh("t")
        c = self.fresh("c")
        ms = []
        out, bnd = [], []
        cb = (0, 0)
        for k in range(19):
            terms = []
            tb = [0, 0]
            for i in range(10):
                j = k - i
                if not (0 <= j < 10):
                    continue
                if sq:
                    if i > j:
                        continue
                    if i == j:
                        terms.append(("mul", a.n[i], a.n[i]))
                        iv = ival_mul(a.b[i], a.b[i])
                        if a.b[i][0] <= 0 <= a.b[i][1]:
                            iv = (0, iv[1])
                    else:
                        terms.append(("mul", a.n[i], d[j]))
                        iv = ival_mul(a.b[i], db[j])
                else:
                    terms.append(("mul", a.n[i], b.n[j]))
                    iv = ival_mul(a.b[i], b.b[j])
                tb[0] += iv[0]
                tb[1] += iv[1]
            if k > 0:
                terms.append(("var", c))
                tb[0] += cb[0]
                tb[1] += cb[1]
            for src, sh, sg in [(k - 3, 18, 1), (k - 7, 10, 1), (k - 8, 16, -1), (k - 9, 22, 1)]:
                if 0 <= src < 10:
                    terms.append(("sh", ms[src], sh, sg))
                    if sg > 0:
                        tb[1] += M << sh
                    else:
                        tb[0] -= M << sh
            chk(tb, "col")
            assert -LIM < tb[0] and tb[1] < LIM, ("col", k, tb)
            expr = None
            for tm in terms:
                if tm[0] == "mul":
                    e = "wmul(%s, %s)" % (tm[1], tm[2])
                elif tm[0] == "var":
                    e = tm[1]
                else:
                    e = "(%s << %d)" % (tm[1], tm[2])
                if expr is None:
                    expr = e
                    assert tm[0] == "mul"
                else:
                    expr = "%s(%s, %s)" % ("wsub" if tm[0] == "sh" and tm[3] < 0 else "wadd", expr, e)
            if k == 0:
                self.let(t, expr, ("col", terms))
            else:
                self.set(t, expr, ("col", terms))
            v = self.fresh("m" if k < 10 else "o")
            self.let(v, "%s & 67108863" % t, ("and", t))
            if k < 10:
                ms.append(v)
            else:
                out.append(v)
                bnd.append((0, M))
            if k == 0:
                self.let(c, "sar(%s, 26)" % t, ("sar", t))
            else:
                self.set(c, "sar(%s, 26)" % t, ("sar", t))
            cb = (tb[0] >> 26, tb[1] >> 26)
        out.append(c)
        bnd.append(cb)
        # c is reassigned by the next mul only if it shares the name; names are fresh.
        return FE(out, bnd, True)

    def sqr(self, a):
        return self.mul(a, a, True)


# ---- emulation ----

W = 2**64


def s64(x):
    x %= W
    return x - W if x >= 2**63 else x


def emulate(ops, env, mem):
    for op in ops:
        dst, kind = op[0], op[1]
        a = op[2:]
        if kind == "load":
            v = mem[(a[0], a[1], a[2])]
        elif kind == "store":
            mem[(a[0], "out", a[2])] = env[a[1]]
            continue
        elif kind == "mov":
            v = env[a[0]]
        elif kind == "add":
            v = s64(env[a[0]] + env[a[1]])
        elif kind == "sub":
            v = s64(env[a[0]] - env[a[1]])
        elif kind == "and":
            v = env[a[0]] & M
        elif kind == "andk":
            v = env[a[0]] & a[1]
        elif kind == "sar":
            v = env[a[0]] >> 26
        elif kind == "sarn":
            v = env[a[0]] >> a[1]
        elif kind == "mulk":
            v = s64(env[a[0]] * a[1])
        elif kind == "addsh":
            v = s64(env[a[0]] + (env[a[1]] << a[2]))
        elif kind == "subsh":
            v = s64(env[a[0]] - (env[a[1]] << a[2]))
        elif kind == "neg":
            v = s64(-env[a[0]])
        elif kind == "col":
            v = 0
            for tm in a[0]:
                if tm[0] == "mul":
                    p = env[tm[1]] * env[tm[2]]
                    assert -2**63 < p < 2**63
                    v += p
                elif tm[0] == "var":
                    v += env[tm[1]]
                else:
                    v += tm[3] * (env[tm[1]] << tm[2])
                assert -2**63 < v < 2**63, "column overflow"
        else:
            raise ValueError(kind)
        assert -2**63 <= v < 2**63, (kind, v)
        env[dst] = v


def val(ls):
    return sum(l << (26 * i) for i, l in enumerate(ls))


# ---- point formulas (the field ops of one function) ----

def f_dbl(g):
    """q = 2 p, dbl-2001-b with a = -3 (3M + 5S)."""
    X = g.load("pb", "X")
    Y = g.load("pb + 10", "Y")
    Z = g.load("pb + 20", "Z")
    delta = g.sqr(Z)
    gamma = g.sqr(Y)
    beta = g.mul(X, gamma)
    alpha = g.small(g.mul(g.sub(X, delta), g.add(X, delta)), 3)
    yz = g.add(Y, Z)
    Z3 = g.sub(g.sub(g.sqr(yz), gamma), delta)
    b4 = g.small(beta, 4)
    X3 = g.sub(g.sqr(alpha), g.small(beta, 8))
    X3 = g.fit(X3)
    g4 = g.small(g.sqr(gamma), 8)
    Y3 = g.sub(g.mul(alpha, g.sub(b4, X3)), g4)
    g.store("qb", X3)
    g.store("qb + 10", Y3)
    g.store("qb + 20", Z3)


def f_add(g, mixed):
    """q = p + (+-)a, add-1998-cmo-2 (mixed: a affine, 8M + 3S; else 12M + 4S).
    Returns 1 without writing q when H = 0 mod p (H and r left in pool
    elements P2G_H, P2G_RR for the caller)."""
    X1 = g.load("pb", "X")
    Y1 = g.load("pb + 10", "Y")
    Z1 = g.load("pb + 20", "Z")
    X2 = g.load("ab", "X2")
    Y2 = g.load("ab + 10", "Y2")
    g.emit("if neg == 1 {")
    for i in range(10):
        g.emit("%s = wsub(0, %s);" % (Y2.n[i], Y2.n[i]), 2)
    g.emit("}")
    g.ops.append(("__neg__", Y2.n))
    Y2.b = [(min(lo, -hi), max(hi, -lo)) for lo, hi in Y2.b]
    Y2.normed = False
    z1z1 = g.sqr(Z1)
    U2 = g.mul(X2, z1z1)
    S2 = g.mul(Y2, g.mul(Z1, z1z1))
    if mixed:
        U1, S1 = X1, Y1
    else:
        Z2 = g.load("ab + 20", "Z2")
        z2z2 = g.sqr(Z2)
        U1 = g.mul(X1, z2z2)
        S1 = g.mul(Y1, g.mul(Z2, z2z2))
    H = g.sub(U2, U1)
    Rr = g.sub(S2, S1)
    # H = 0 mod p needs H = k p with |k| small, so H = -k mod 2^26.
    g.emit("if ((wadd(%s, 16) & 67108863) <= 32) {" % H.n[0])
    g.store_inner = True
    lines0 = len(g.lines)
    g.store("P2G_H * 10", H)
    g.store("P2G_RR * 10", Rr)
    for i in range(lines0, len(g.lines)):
        g.lines[i] = "    " + g.lines[i]
    g.emit("    if p2_isz26(P2G_H) == 1 {")
    g.emit("        return 1;")
    g.emit("    }")
    g.emit("}")
    hh = g.sqr(H)
    hhh = g.mul(H, hh)
    V = g.mul(U1, hh)
    X3 = g.sub(g.sub(g.sqr(Rr), hhh), g.add(V, V))
    X3 = g.fit(X3)
    Y3 = g.sub(g.mul(Rr, g.sub(V, X3)), g.mul(S1, hhh))
    if mixed:
        Z3 = g.mul(Z1, H)
    else:
        Z3 = g.mul(g.mul(Z1, Z2), H)
    g.store("qb", X3)
    g.store("qb + 10", Y3)
    g.store("qb + 20", Z3)


def f_mul(g):
    A = g.load("ab", "A")
    B = g.load("bb", "B")
    g.store("db", g.mul(A, B))


def check_formula(fn, nin, ref, trials=300):
    rng = random.Random(5)
    g = Gen()
    fn(g)
    edge = [0, 1, P - 1, P, 2**256 - 1, 2**258, -(2**258), 2**259 - 1, -(2**259) + 1]
    for t in range(trials):
        mem = {}
        xs = []
        for inp in nin:
            for c in range(inp[1]):
                # a random element satisfying INV, sometimes at its edges
                if t % 3 == 0:
                    ls = [rng.choice([0, M]) for _ in range(9)] + [rng.choice([INV[9][0], INV[9][1], 0])]
                else:
                    ls = [rng.randrange(0, M + 1) for _ in range(9)] + [rng.randrange(INV[9][0], INV[9][1] + 1)]
                for i in range(10):
                    mem[(inp[0][c], inp[2][c], i)] = ls[i]
                xs.append(val(ls))
        env = {"neg": 0}
        neg = rng.randrange(2)
        ops = []
        for op in g.ops:
            if op[0] == "__neg__":
                if neg:
                    ops.append(("__negnow__", op[1]))
                continue
            ops.append(op)
        for op in ops:
            if op[0] == "__negnow__":
                for nm in op[1]:
                    env[nm] = s64(-env[nm])
                continue
            emulate([op], env, mem)
        got = {}
        for (b, o, i), v in mem.items():
            if o == "out":
                got.setdefault(b, [0] * 10)[i] = v
        for b, ls in got.items():
            for i in range(10):
                assert INV[i][0] <= ls[i] <= INV[i][1], (b, i, ls[i])
        ref(xs, got, neg)


def ref_mul(xs, got, neg):
    a, b = xs
    assert (val(got["db"]) - a * b * pow(R, -1, P)) % P == 0


def ref_dbl(xs, got, neg):
    ri = pow(R, -1, P)
    X, Y, Z = [x * ri % P for x in xs]
    d = Z * Z % P
    gm = Y * Y % P
    be = X * gm % P
    al = 3 * (X - d) * (X + d) % P
    X3 = (al * al - 8 * be) % P
    Z3 = ((Y + Z) ** 2 - gm - d) % P
    Y3 = (al * (4 * be - X3) - 8 * gm * gm) % P
    for nm, v in [("qb", X3), ("qb + 10", Y3), ("qb + 20", Z3)]:
        assert (val(got[nm]) * ri - v) % P == 0, nm


def ref_add(mixed):
    def f(xs, got, neg):
        ri = pow(R, -1, P)
        v = [x * ri % P for x in xs]
        X1, Y1, Z1, X2, Y2 = v[:5]
        Z2 = v[5] if not mixed else 1
        if neg:
            Y2 = -Y2 % P
        U1 = X1 * Z2 * Z2 % P
        U2 = X2 * Z1 * Z1 % P
        S1 = Y1 * Z2 ** 3 % P
        S2 = Y2 * Z1 ** 3 % P
        H = (U2 - U1) % P
        r = (S2 - S1) % P
        if H == 0:
            return
        X3 = (r * r - H ** 3 - 2 * U1 * H * H) % P
        Y3 = (r * (U1 * H * H - X3) - S1 * H ** 3) % P
        Z3 = Z1 * Z2 * H % P
        for nm, w in [("qb", X3), ("qb + 10", Y3), ("qb + 20", Z3)]:
            assert (val(got[nm]) * ri - w) % P == 0, nm
    return f


def emit_fn(header, body_fn, ret0=True):
    g = Gen()
    body_fn(g)
    out = [header]
    out += g.lines
    out.append("    return 0;")
    out.append("}")
    return "\n".join(out), g


def gtab():
    def add(p1, p2):
        if p1 is None:
            return p2
        x1, y1 = p1
        x2, y2 = p2
        if x1 == x2:
            l = (3 * x1 * x1 - 3) * pow(2 * y1, -1, P) % P
        else:
            l = (y2 - y1) * pow(x2 - x1, -1, P) % P
        x3 = (l * l - x1 - x2) % P
        return (x3, (l * (x1 - x3) - y1) % P)
    G = (GX, GY)
    G2 = add(G, G)
    pts = [G]
    for i in range(1, NG):
        pts.append(add(pts[-1], G2))
    lines = ["// Affine odd multiples (2i + 1) G, i < %d, Montgomery radix 2^26: x at" % NG,
             "// element P2G_GTAB + 2i, y at P2G_GTAB + 2i + 1.",
             "fn p2_init_gtab26() -> u64 {"]
    for i, (x, y) in enumerate(pts):
        for k, c in enumerate((x, y)):
            lines.append("    p2_set26(P2G_GTAB + %d, %s);" % (2 * i + k, ", ".join(str(l) for l in limbs(c * R % P))))
    lines.append("    return 0;")
    lines.append("}")
    return "\n".join(lines)


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "../../../src-tl/crypto/p256.tl")
    parts = []
    consts = ["const P2_ONE26_%d = %d;" % (i, l) for i, l in enumerate(limbs(R % P))]
    consts += ["const P2_RR26_%d = %d;" % (i, l) for i, l in enumerate(limbs(R * R % P))]
    consts += ["const P2_P26_%d = %d;" % (i, l) for i, l in enumerate(limbs(P))]
    consts.append("const P2_GWIN = %d;" % GWIN)
    parts.append("\n".join(consts))
    s, g = emit_fn("// d = a b R^-1 mod p on pool elements (INV in and out).\nfn p2_mul26(d: u64, a: u64, b: u64) -> u64 {\n    let ab = a * 10;\n    let bb = b * 10;\n    let db = d * 10;", f_mul)
    check_formula(f_mul, [(["ab", "bb"], 2, ["A", "B"])], ref_mul)
    parts.append(s)
    s, g = emit_fn("// q = 2 p (Jacobian, Montgomery radix 2^26; q may be p). The caller skips\n// infinity; P-256 has no point with Y = 0.\nfn p2_dbl26(q: u64, p: u64) -> u64 {\n    let pb = p * 10;\n    let qb = q * 10;", f_dbl)
    check_formula(f_dbl, [(["pb", "pb + 10", "pb + 20"], 3, ["X", "Y", "Z"])], ref_dbl)
    parts.append(s)
    nlines_dbl = len(g.lines)
    for mixed in (1, 0):
        name = "p2_madd26" if mixed else "p2_jadd26"
        what = "a affine (x, y at elements a, a + 1)" if mixed else "a Jacobian"
        hdr = ("// q = p + (neg ? -a : a), %s; q may be p. Returns 1 without\n"
               "// writing q when H = 0 mod p (p = +-a), leaving H and r in P2G_H and P2G_RR.\n"
               "fn %s(q: u64, p: u64, a: u64, neg: u64) -> u64 {\n    let pb = p * 10;\n    let qb = q * 10;\n    let ab = a * 10;") % (what, name)
        s, g = emit_fn(hdr, lambda g, m=mixed: f_add(g, m))
        ins = [(["pb", "pb + 10", "pb + 20", "ab", "ab + 10"] + ([] if mixed else ["ab + 20"]), 5 if mixed else 6,
                ["X", "Y", "Z", "X2", "Y2"] + ([] if mixed else ["Z2"]))]
        check_formula(lambda g, m=mixed: f_add(g, m), ins, ref_add(mixed))
        parts.append(s)
    parts.append(gtab())
    src = open(path).read()
    b = src.index("// BEGIN GENERATED fe26")
    e = src.index("// END GENERATED fe26")
    src = src[:b] + "// BEGIN GENERATED fe26 by tests/crypto/p256/gen_fe26.py: do not edit by hand.\n\n" + "\n\n".join(parts) + "\n" + src[e:]
    open(path, "w").write(src)
    print("ok: bounds proven by intervals, formulas checked by emulation; dbl %d lines" % nlines_dbl)


if __name__ == "__main__":
    main()


#!/usr/bin/env python3
# BN254 (alt_bn128) precompile vectors for src-tl/crypto/bn254_precompile.tl
# from py_ecc (pip install py_ecc), in the drivers/bn254.tl line format:
#   a IN OUT / m IN OUT / p IN OUT    (OUT hex or "fail"; IN "-" if empty)
# usage: vectors.py OUT COUNT [SEED]        random vectors (COUNT per op)
#        vectors.py published JSONDIR OUT   go-ethereum's core/vm/testdata/
#            precompiles bn256{Add,ScalarMul,Pairing}.json plus hand-built
#            invalid inputs (EIP-196/197 failure rules), for published.txt
# Random vectors: points aG, P = Q, P = -Q, infinity, scalars 0 / r / >= r /
# 2^256-1, inputs cut short (right zero-padding) or with junk past 128 / 96
# bytes (truncation), pairings e(aP, bQ) e(-abP, Q) = 1 (and a wrong one),
# infinity pairs, and invalid inputs: coordinate >= p, off the curve, G2
# points off the subgroup, pairing length not a multiple of 192.
import json, os, random, sys
from py_ecc import optimized_bn128 as B
from py_ecc.fields import optimized_bn128_FQ as FQ, optimized_bn128_FQ2 as FQ2

P = B.field_modulus
R = B.curve_order

def be(x):
    return x.to_bytes(32, 'big')

def g1_enc(pt):
    if pt is None or B.is_inf(pt):
        return bytes(64)
    x, y = B.normalize(pt)
    return be(x.n) + be(y.n)

def g2_enc(pt):
    if pt is None or B.is_inf(pt):
        return bytes(128)
    x, y = B.normalize(pt)
    return be(x.coeffs[1]) + be(x.coeffs[0]) + be(y.coeffs[1]) + be(y.coeffs[0])

def g1_dec(b):
    x, y = int.from_bytes(b[:32], 'big'), int.from_bytes(b[32:64], 'big')
    if x >= P or y >= P:
        return False
    if x == 0 and y == 0:
        return None
    pt = (FQ(x), FQ(y), FQ(1))
    return pt if B.is_on_curve(pt, B.b) else False

def g2_dec(b):
    v = [int.from_bytes(b[i:i + 32], 'big') for i in range(0, 128, 32)]
    if any(c >= P for c in v):
        return False
    if all(c == 0 for c in v):
        return None
    pt = (FQ2([v[1], v[0]]), FQ2([v[3], v[2]]), FQ2.one())
    if not B.is_on_curve(pt, B.b2):
        return False
    return pt if B.is_inf(B.multiply(pt, R)) else False

def ref_add(inp):
    b = (inp + bytes(128))[:128]
    p, q = g1_dec(b[:64]), g1_dec(b[64:])
    if p is False or q is False:
        return None
    if p is None:
        return g1_enc(q)
    if q is None:
        return g1_enc(p)
    return g1_enc(B.add(p, q))

def ref_mul(inp):
    b = (inp + bytes(96))[:96]
    p = g1_dec(b[:64])
    if p is False:
        return None
    k = int.from_bytes(b[64:], 'big')
    if p is None or k % R == 0:
        return bytes(64)
    return g1_enc(B.multiply(p, k % R))

# Pairing outputs come from constructions (or the published files), so this
# only validates; full pairings in py_ecc are too slow to run per vector.
def valid_pairing_input(inp):
    if len(inp) % 192:
        return False
    for i in range(0, len(inp), 192):
        if g1_dec(inp[i:i + 64]) is False or g2_dec(inp[i + 64:i + 192]) is False:
            return False
    return True

def word(v):
    return bytes(31) + bytes([v])

def line(op, inp, out):
    return '%s %s %s' % (op, inp.hex() or '-', 'fail' if out is None else out.hex())

def fp2_sqrt(a):
    # p = 3 mod 4 (Adj and Rodriguez-Henriquez, algorithm 9)
    a1 = a ** ((P - 3) // 4)
    alpha = a1 * a1 * a
    x0 = a1 * a
    if alpha == FQ2([P - 1, 0]):
        x = FQ2([0, 1]) * x0
    else:
        x = (FQ2.one() + alpha) ** ((P - 1) // 2) * x0
    return x if x * x == a else None

def twist_off_subgroup(rng):
    while True:
        x = FQ2([rng.randrange(P), rng.randrange(P)])
        y = fp2_sqrt(x ** 3 + B.b2)
        if y is not None:
            pt = (x, y, FQ2.one())
            if not B.is_inf(B.multiply(pt, R)):
                return pt

def rnd_g1(rng):
    return B.multiply(B.G1, rng.randrange(1, R))

def rnd_g2(rng):
    return B.multiply(B.G2, rng.randrange(1, R))

def bad_g1(rng):
    k = rng.randrange(3)
    if k == 0:   # x >= p
        pt = rnd_g1(rng)
        x, y = B.normalize(pt)
        return be(x.n + P) + be(y.n)
    if k == 1:   # y >= p
        return be(B.normalize(rnd_g1(rng))[0].n) + be(P + rng.randrange(2 ** 256 - P))
    x = rng.randrange(P)  # off the curve (y^2 = x^3 + 3 has 1 solution pair at most)
    return be(x) + be(rng.randrange(P))

def fix64(b):
    return (b + bytes(64))[:64]

def add_cases(rng, n):
    out = []
    for i in range(n):
        k = i % 8
        p = rnd_g1(rng)
        if k == 0:
            inp = g1_enc(p) + g1_enc(p)
        elif k == 1:
            inp = g1_enc(p) + g1_enc(B.neg(p))
        elif k == 2:
            inp = g1_enc(p) + bytes(64) if rng.random() < .5 else bytes(64) + g1_enc(p)
        elif k == 3:
            inp = g1_enc(p) + g1_enc(rnd_g1(rng))
            inp = inp[:rng.randrange(len(inp) + 1)]
        elif k == 4:
            inp = g1_enc(p) + g1_enc(rnd_g1(rng)) + rng.randbytes(rng.randrange(1, 80))
        elif k == 5:
            inp = fix64(bad_g1(rng)) + g1_enc(p)
            if rng.random() < .5:
                inp = inp[64:] + inp[:64]
        else:
            inp = g1_enc(p) + g1_enc(rnd_g1(rng))
        out.append(line('a', inp, ref_add(inp)))
    return out

def mul_cases(rng, n):
    out = []
    for i in range(n):
        k = i % 8
        p = g1_enc(rnd_g1(rng))
        s = rng.randrange(2 ** 256)
        if k == 0:
            s = rng.choice([0, 1, R - 1, R, R + 1, 2 ** 256 - 1, rng.randrange(R, 2 ** 256)])
        if k == 1:
            p = bytes(64)
        inp = p + be(s)
        if k == 2:
            inp = inp[:rng.randrange(len(inp) + 1)]
        elif k == 3:
            inp = inp + rng.randbytes(rng.randrange(1, 80))
        elif k == 4:
            inp = fix64(bad_g1(rng)) + be(s)
        elif k == 5:
            inp = p + be(rng.randrange(2 ** 64))
        out.append(line('m', inp, ref_mul(inp)))
    return out

def pairing_cases(rng, n):
    out = []
    for i in range(n):
        k = i % 8
        a, b = rng.randrange(1, R), rng.randrange(1, R)
        p, q = rnd_g1(rng), rnd_g2(rng)
        good = g1_enc(B.multiply(p, a)) + g2_enc(B.multiply(q, b))
        neg = g1_enc(B.neg(B.multiply(p, a * b % R))) + g2_enc(q)
        if k == 0:
            out.append(line('p', good + neg, word(1)))
        elif k == 1:
            wrong = g1_enc(B.neg(B.multiply(p, (a * b + 1) % R))) + g2_enc(q)
            out.append(line('p', good + wrong, word(0)))
        elif k == 2:   # infinity pairs contribute 1
            inf = rng.choice([bytes(64) + g2_enc(q), g1_enc(p) + bytes(128), bytes(192)])
            pairs = [good, neg, inf]
            rng.shuffle(pairs)
            out.append(line('p', b''.join(pairs), word(1)))
        elif k == 3:   # bad length
            inp = (good + neg)[:rng.choice([1, 64, 191, 193, 383])]
            if rng.random() < .5:
                inp = good + neg + rng.randbytes(rng.randrange(1, 191))
            out.append(line('p', inp, None))
        elif k == 4:   # G2 on the twist, off the subgroup
            inp = good + g1_enc(p) + g2_enc(twist_off_subgroup(rng))
            assert not valid_pairing_input(inp)
            out.append(line('p', inp, None))
        elif k == 5:   # G2 coordinate >= p, or off the curve
            g2 = bytearray(g2_enc(q))
            j = rng.randrange(4)
            if rng.random() < .5:
                g2[32 * j:32 * j + 32] = be(P + rng.randrange(2 ** 256 - P))
            else:
                g2[32 * j + 31] ^= 1
            inp = good + g1_enc(p) + bytes(g2)
            assert not valid_pairing_input(inp)
            out.append(line('p', inp, None))
        elif k == 6:   # bad G1
            inp = fix64(bad_g1(rng)) + g2_enc(q)
            assert not valid_pairing_input(inp)
            out.append(line('p', good + inp, None))
        else:          # e(P, Q)^c e(-cP, Q) with three pairs
            c = rng.randrange(1, R)
            inp = g1_enc(p) + g2_enc(B.multiply(q, c)) + g1_enc(B.neg(B.multiply(p, c))) + g2_enc(q) + bytes(64) + g2_enc(q)
            out.append(line('p', inp, word(1)))
    return out

def published(jdir, path):
    lines = ['# go-ethereum core/vm/testdata/precompiles bn256{Add,ScalarMul,Pairing}.json',
             '# (converted by tests/crypto/bn254/vectors.py published), then hand-built',
             '# invalid inputs (seed 196197).']
    for op, f in (('a', 'bn256Add.json'), ('m', 'bn256ScalarMul.json'), ('p', 'bn256Pairing.json')):
        lines.append('# ' + f)
        for v in json.load(open(os.path.join(jdir, f))):
            inp = bytes.fromhex(v['Input'])
            exp = bytes.fromhex(v['Expected'])
            if op == 'a':
                assert ref_add(inp) == exp, v['Name']
            if op == 'm':
                assert ref_mul(inp) == exp, v['Name']
            lines.append(line(op, inp, exp))
    rng = random.Random(196197)
    lines.append('# invalid: coordinate >= p, off the curve, G2 off the subgroup, bad length')
    pt = B.normalize(B.G1)
    lines.append(line('a', be(P) + be(0) + bytes(64), None))
    lines.append(line('a', bytes(64) + be(1) + be(2 + P), None))
    lines.append(line('a', be(1) + be(3) + bytes(64), None))
    lines.append(line('a', be(0) + be(1), None))
    lines.append(line('m', be(1) + be(2 + P) + be(2), None))
    lines.append(line('m', be(1) + be(3) + be(0), None))
    lines.append(line('m', be(0) + be(P) + be(0), None))
    g1 = g1_enc(B.G1)
    g2 = g2_enc(B.G2)
    lines.append(line('p', g1 + g2[:127], None))
    lines.append(line('p', g1 + g2 + bytes(1), None))
    lines.append(line('p', g1 + g2_enc(twist_off_subgroup(rng)), None))
    lines.append(line('p', bytes(64) + g2_enc(twist_off_subgroup(rng)), None))
    lines.append(line('p', g1 + be(P) + g2[32:], None))
    lines.append(line('p', g1 + g2[:96] + be(P), None))
    bad = bytearray(g2)
    bad[127] ^= 1
    lines.append(line('p', g1 + bytes(bad), None))
    lines.append(line('p', be(1) + be(3) + g2, None))
    lines.append('# valid edges: empty pairing, infinity pairs, e(G1, G2) alone')
    lines.append(line('p', b'', word(1)))
    lines.append(line('p', bytes(192), word(1)))
    lines.append(line('p', bytes(64) + g2, word(1)))
    lines.append(line('p', g1 + g2, word(0)))
    lines.append(line('a', b'', bytes(64)))
    lines.append(line('m', b'', bytes(64)))
    open(path, 'w').write('\n'.join(lines) + '\n')
    return len(lines)

def main():
    if sys.argv[1] == 'published':
        published(sys.argv[2], sys.argv[3])
        return
    path, count = sys.argv[1], int(sys.argv[2])
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else random.randrange(2 ** 32)
    rng = random.Random(seed)
    lines = ['# random, vectors.py %s %d %d' % ('OUT', count, seed)]
    lines += add_cases(rng, count) + mul_cases(rng, count) + pairing_cases(rng, max(1, count // 4))
    open(path, 'w').write('\n'.join(lines) + '\n')
    print(seed)

main()

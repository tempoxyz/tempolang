#!/usr/bin/env python3
# Generates src-tl/crypto/bls12381_fpmul.tl: ct_fp_mul and ct_fp_sqr as
# straight-line code (no loops or array temps) over the 14 x 28-bit limbs,
# Montgomery product scanning as the loop version in bls12381_fp.tl had,
# plus straight-line ct_fp_copy/select/add/addnr/sub.
import os
NL = 14
p = 0x1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab
PL = [(p >> (28 * i)) & ((1 << 28) - 1) for i in range(NL)]
def body(sq, two=False):
    o = []
    o.append('    let ao = a * NL;')
    if not sq:
        o.append('    let bo = b * NL;')
    if two:
        o.append('    let co = c * NL;')
        o.append('    let eo = e * NL;')
    for i in range(NL):
        o.append('    let a%d = fe[ao + %d];' % (i, i))
    if not sq:
        for i in range(NL):
            o.append('    let b%d = fe[bo + %d];' % (i, i))
    if two:
        for i in range(NL):
            o.append('    let c%d = fe[co + %d];' % (i, i))
        for i in range(NL):
            o.append('    let e%d = fe[eo + %d];' % (i, i))
    B = 'a' if sq else 'b'
    def aterms(i, lo, hi):
        # sum of a_j * B_(i-j) for j in [lo, hi]
        js = [j for j in range(lo, hi + 1)]
        if not sq:
            return ['a%d * b%d' % (j, i - j) for j in js] + (['c%d * e%d' % (j, i - j) for j in js] if two else [])
        pairs = [j for j in js if j < i - j]
        t = []
        if pairs:
            t.append('2 * (' + ' + '.join('a%d * a%d' % (j, i - j) for j in pairs) + ')')
        if i % 2 == 0 and lo <= i // 2 <= hi:
            t.append('a%d * a%d' % (i // 2, i // 2))
        return t
    o.append('    let acc = 0;')
    for i in range(NL):
        terms = aterms(i, 0, i) + ['m%d * %d' % (j, PL[i - j]) for j in range(i) if PL[i - j]]
        o.append('    acc = acc + ' + ' + '.join(terms) + ';')
        o.append('    let m%d = wmul(acc, BLS_PINV) & LMASK;' % i)
        o.append('    acc = (acc + m%d * %d) >> BFP_LW;' % (i, PL[0]))
    for i in range(NL, 2 * NL - 1):
        terms = aterms(i, i - NL + 1, NL - 1) + ['m%d * %d' % (j, PL[i - j]) for j in range(i - NL + 1, NL) if PL[i - j]]
        o.append('    acc = acc + ' + ' + '.join(terms) + ';')
        o.append('    let t%d = acc & LMASK;' % (i - NL))
        o.append('    acc = acc >> BFP_LW;')
    o.append('    let t13 = acc;')
    # conditional subtraction of p
    o.append('    let w = 0;')
    for i in range(NL):
        o.append('    let v%d = t%d + %d - w;' % (i, i, (1 << 28) - PL[i]))
        o.append('    w = 1 - (v%d >> BFP_LW);' % i)
    o.append('    let m = wsub(0, w);')
    o.append('    let n = m ^ ALL1;')
    o.append('    let dd = d * NL;')
    for i in range(NL):
        o.append('    fe[dd + %d] = (t%d & m) | (v%d & n & LMASK);' % (i, i, i))
    o.append('    return 0;')
    return o

def gen_addsub():
    o = []
    # copy
    o += ['// ct-public: d a', 'fn ct_fp_copy(d: u64, a: u64) -> u64 {', '    let ao = a * NL;', '    let dd = d * NL;']
    for i in range(NL):
        o.append('    fe[dd + %d] = fe[ao + %d];' % (i, i))
    o += ['    return 0;', '}', '']
    # select
    o += ['// d = bit ? a : b (bit 0 or 1).', '// ct-public: d a b', 'fn ct_fp_select(d: u64, bit: u64, a: u64, b: u64) -> u64 {',
          '    let m = wsub(0, bit);', '    let n = m ^ ALL1;', '    let ao = a * NL;', '    let bo = b * NL;', '    let dd = d * NL;']
    for i in range(NL):
        o.append('    fe[dd + %d] = (fe[ao + %d] & m) | (fe[bo + %d] & n);' % (i, i, i))
    o += ['    return 0;', '}', '']
    # add without reduction (result < 2^392, limbs normalized): for ct_fp_mul inputs < 2p
    for name, red in (('ct_fp_addnr', False), ('ct_fp_add', True)):
        o += ['// ct-public: d a b', 'fn %s(d: u64, a: u64, b: u64) -> u64 {' % name, '    let ao = a * NL;', '    let bo = b * NL;', '    let dd = d * NL;', '    let c = 0;']
        for i in range(NL):
            o.append('    let s%d = fe[ao + %d] + fe[bo + %d] + c;' % (i, i, i))
            if i < NL - 1:
                o.append('    c = s%d >> BFP_LW;' % i)
                o.append('    s%d = s%d & LMASK;' % (i, i))
        if not red:
            for i in range(NL):
                o.append('    fe[dd + %d] = s%d;' % (i, i))
        else:
            o.append('    let w = 0;')
            for i in range(NL):
                o.append('    let v%d = s%d + %d - w;' % (i, i, (1 << 28) - PL[i]))
                o.append('    w = 1 - (v%d >> BFP_LW);' % i)
            o.append('    let m = wsub(0, w);')
            o.append('    let n = m ^ ALL1;')
            for i in range(NL):
                o.append('    fe[dd + %d] = (s%d & m) | (v%d & n & LMASK);' % (i, i, i))
        o += ['    return 0;', '}', '']
    # sub
    o += ['// ct-public: d a b', 'fn ct_fp_sub(d: u64, a: u64, b: u64) -> u64 {', '    let ao = a * NL;', '    let bo = b * NL;', '    let dd = d * NL;', '    let w = 0;']
    for i in range(NL):
        o.append('    let s%d = fe[ao + %d] + 268435456 - fe[bo + %d] - w;' % (i, i, i))
        o.append('    w = 1 - (s%d >> BFP_LW);' % i)
    o.append('    let m = wsub(0, w) & LMASK;')
    o.append('    let c = 0;')
    for i in range(NL):
        o.append('    let v%d = (s%d & LMASK) + (m & %d) + c;' % (i, i, PL[i]))
        o.append('    c = v%d >> BFP_LW;' % i)
        o.append('    fe[dd + %d] = v%d & LMASK;' % (i, i))
    o += ['    return 0;', '}', '']
    return o



# ---- bls5: lazy (double-width) reduction ----
# A wide value is a slot of bfw (BFW_LIMBS = 28 signed limbs, two's
# complement in u64, base 2^28): an unreduced sum of products a b (each a
# value < 2^784) awaiting one Montgomery reduction. ct_fp_redcw adds
# BFW_K = 128 p^2 (so the signed value is nonnegative for every caller:
# bounds.py-style interval analysis in the header of bls12381_tower.tl)
# and reduces with an arithmetic shift emulated by a 2^62 bias.
K = 128 * p * p
KL = [(K >> (28 * i)) & ((1 << 28) - 1) for i in range(27)] + [K >> (28 * 27)]
assert sum(v << (28 * i) for i, v in enumerate(KL)) == K
def prodcols(X, Y, out):
    o = ['    let c = 0;']
    for i in range(2 * NL - 1):
        terms = ['%s%d * %s%d' % (X, j, Y, i - j) for j in range(max(0, i - NL + 1), min(i, NL - 1) + 1)]
        o.append('    let s%s%d = c + %s;' % (out, i, ' + '.join(terms)))
        o.append('    let %s%d = s%s%d & LMASK;' % (out, i, out, i))
        o.append('    c = s%s%d >> BFP_LW;' % (out, i))
    o.append('    let %s27 = c;' % out)
    return o
def gen_wide():
    o = ['// w, w + 1 (wide) = a b for Fp2 slots a, b (Karatsuba: re = a0 b0 - a1 b1,',
         '// im = (a0 + a1)(b0 + b1) - a0 b0 - a1 b1). Inputs: Fp slots with limbs',
         '// < 2^28 (reduced, or ct_fp_addnr sums < 2^392).',
         '// ct-public: w a b',
         'fn ct_fp2_mulw(w: u64, a: u64, b: u64) -> u64 {',
         '    let ao = a * NL;', '    let bo = b * NL;']
    for i in range(NL):
        o.append('    let p%d = fe[ao + %d];' % (i, i))
        o.append('    let q%d = fe[ao + %d];' % (i, i + NL))
        o.append('    let r%d = fe[bo + %d];' % (i, i))
        o.append('    let s%d = fe[bo + %d];' % (i, i + NL))
        o.append('    let u%d = p%d + q%d;' % (i, i, i))
        o.append('    let v%d = r%d + s%d;' % (i, i, i))
    o += prodcols('p', 'r', 'x') + prodcols('q', 's', 'y') + prodcols('u', 'v', 'z')
    o.append('    let wo = w * BFW_LIMBS;')
    for i in range(28):
        o.append('    bfw[wo + %d] = wsub(x%d, y%d);' % (i, i, i))
        o.append('    bfw[wo + %d] = wsub(wsub(z%d, x%d), y%d);' % (i + 28, i, i, i))
    o += ['    return 0;', '}', '']
    for name, op, n in (('ct_fpw2_add', 'wadd', 56), ('ct_fpw2_sub', 'wsub', 56)):
        o += ['// Fp2 wide (two slots) %s.' % ('sum' if op == 'wadd' else 'difference'),
              '// ct-public: w x y', 'fn %s(w: u64, x: u64, y: u64) -> u64 {' % name,
              '    let wo = w * BFW_LIMBS;', '    let xo = x * BFW_LIMBS;', '    let yo = y * BFW_LIMBS;']
        for i in range(n):
            o.append('    bfw[wo + %d] = %s(bfw[xo + %d], bfw[yo + %d]);' % (i, op, i, i))
        o += ['    return 0;', '}', '']
    o += ['// Fp2 wide w = x (u + 1) = (x0 - x1, x0 + x1); w may alias x.',
          '// ct-public: w x', 'fn ct_fpw2_mulxi(w: u64, x: u64) -> u64 {',
          '    let wo = w * BFW_LIMBS;', '    let xo = x * BFW_LIMBS;']
    for i in range(28):
        o.append('    let e%d = bfw[xo + %d];' % (i, i))
        o.append('    let f%d = bfw[xo + %d];' % (i, i + 28))
        o.append('    bfw[wo + %d] = wsub(e%d, f%d);' % (i, i, i))
        o.append('    bfw[wo + %d] = wadd(e%d, f%d);' % (i + 28, i, i))
    o += ['    return 0;', '}', '']
    o += ['// d = (w + 128 p^2) / 2^392 mod p, fully reduced, for a wide w whose value',
          '// lies in (-128 p^2, 2392 p^2) and whose limbs are below 2^40 in magnitude.',
          '// ct-public: d w', 'fn ct_fp_redcw(d: u64, w: u64) -> u64 {', '    let wo = w * BFW_LIMBS;']
    for i in range(28):
        o.append('    let w%d = wadd(bfw[wo + %d], %d);' % (i, i, KL[i]))
    o.append('    let acc = 0;')
    sra = lambda x: 'wsub(wadd(%s, BFW_BIAS) >> BFP_LW, BFW_BIASS)' % x
    for i in range(NL):
        terms = ['m%d * %d' % (j, PL[i - j]) for j in range(i) if PL[i - j]]
        o.append('    acc = wadd(acc, w%d);' % i)
        if terms:
            o.append('    acc = wadd(acc, %s);' % ' + '.join(terms))
        o.append('    let m%d = wmul(acc, BLS_PINV) & LMASK;' % i)
        o.append('    acc = %s;' % sra('wadd(acc, m%d * %d)' % (i, PL[0])))
    for i in range(NL, 2 * NL - 1):
        terms = ['m%d * %d' % (j, PL[i - j]) for j in range(i - NL + 1, NL) if PL[i - j]]
        o.append('    acc = wadd(acc, w%d);' % i)
        if terms:
            o.append('    acc = wadd(acc, %s);' % ' + '.join(terms))
        o.append('    let t%d = acc & LMASK;' % (i - NL))
        o.append('    acc = %s;' % sra('acc'))
    o.append('    let t13 = wadd(acc, w27);')
    o.append('    let bw = 0;')
    for i in range(NL):
        o.append('    let v%d = t%d + %d - bw;' % (i, i, (1 << 28) - PL[i]))
        o.append('    bw = 1 - (v%d >> BFP_LW);' % i)
    o.append('    let m = wsub(0, bw);')
    o.append('    let n = m ^ ALL1;')
    o.append('    let dd = d * NL;')
    for i in range(NL):
        o.append('    fe[dd + %d] = (t%d & m) | (v%d & n & LMASK);' % (i, i, i))
    o += ['    return 0;', '}', '']
    return o


def gen_sqrw():
    P2 = 2 * p
    P2L = [(P2 >> (28 * i)) & ((1 << 28) - 1) for i in range(NL - 1)] + [P2 >> (28 * (NL - 1))]
    assert sum(v << (28 * i) for i, v in enumerate(P2L)) == P2
    o = ['// bls6: w, w + 1 (wide) = a^2 for an Fp2 slot a with reduced coefficients:',
         '// re = (a0 + a1)(a0 + 2p - a1) (congruent to a0^2 - a1^2, in [0, 6p^2)),',
         '// im = (2 a0) a1 (in [0, 2p^2)); two products, no reduction.',
         '// ct-public: w a',
         'fn ct_fp2_sqrw(w: u64, a: u64) -> u64 {',
         '    let ao = a * NL;']
    for i in range(NL):
        o.append('    let p%d = fe[ao + %d];' % (i, i))
        o.append('    let q%d = fe[ao + %d];' % (i, i + NL))
    o.append('    let c = 0;')
    sra = lambda x: 'wsub(wadd(%s, BFW_BIAS) >> BFP_LW, BFW_BIASS)' % x
    for i in range(NL):
        o.append('    let u%d = p%d + q%d;' % (i, i, i))
        o.append('    let t%d = wadd(wsub(p%d + %d, q%d), c);' % (i, i, P2L[i], i))
        if i < NL - 1:
            o.append('    let v%d = t%d & LMASK;' % (i, i))
            o.append('    c = %s;' % sra('t%d' % i))
        else:
            o.append('    let v%d = t%d;' % (i, i))
        o.append('    let r%d = p%d + p%d;' % (i, i, i))
    o += prodcols('u', 'v', 'x') + prodcols('r', 'q', 'y')
    o.append('    let wo = w * BFW_LIMBS;')
    for i in range(28):
        o.append('    bfw[wo + %d] = x%d;' % (i, i))
        o.append('    bfw[wo + %d] = y%d;' % (i + 28, i))
    o += ['    return 0;', '}', '']
    return o

out = ['// BLS12-381 Fp Montgomery multiply and square, generated by',
       '// tests/crypto/bls/gen_fpmul.py: straight-line product scanning over the',
       '// 14 x 28-bit limbs of bls12381_fp.tl (d = a b / 2^392 mod p, fully',
       '// reduced; d may alias a or b). Every column sum stays below 2^62.',
       '',
       '// ct-public: d a b',
       'fn ct_fp_mul(d: u64, a: u64, b: u64) -> u64 {'] + body(False) + ['}', '',
       '// ct-public: d a',
       'fn ct_fp_sqr(d: u64, a: u64) -> u64 {'] + body(True) + ['}', '',
       '// d = (a b + c e) / 2^392 mod p with one reduction (inputs reduced; every',
       '// column sum stays below 2^62, the result below 2p before the final',
       '// subtraction).',
       '// ct-public: d a b c e',
       'fn ct_fp_mul2(d: u64, a: u64, b: u64, c: u64, e: u64) -> u64 {'] + body(False, True) + ['}', '',
       '// Straight-line copy, select, add (ct_fp_addnr skips the final reduction:',
       '// its result is < 2p, a valid ct_fp_mul input) and sub.', ''] + gen_addsub() + gen_wide() + gen_sqrw()
here = os.path.dirname(os.path.abspath(__file__))
open(os.path.join(here, '../../../src-tl/crypto/bls12381_fpmul.tl'), 'w').write('\n'.join(out))


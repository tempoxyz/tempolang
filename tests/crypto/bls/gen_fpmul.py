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
       '// its result is < 2p, a valid ct_fp_mul input) and sub.', ''] + gen_addsub()
here = os.path.dirname(os.path.abspath(__file__))
open(os.path.join(here, '../../../src-tl/crypto/bls12381_fpmul.tl'), 'w').write('\n'.join(out))


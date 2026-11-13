#!/usr/bin/env python3
# Generates src-tl/crypto/bls12381_curve.tl: the same projective point code
# for G1 (over Fp) and G2 (over Fp2) from one template.
import os
here = os.path.dirname(os.path.abspath(__file__))
T = open(os.path.join(here, 'curve_template.tl')).read()
head = open(os.path.join(here, 'curve_head.tl')).read()
inst = [dict(G='g1', F='fp', E='1', T='T_G1', TM='T_G1M', ZERO='S_ZERO', ONE='S_ONE', B='S_B1M', SG='0',
             ENDO='Bowe: sigma(p) = -x^2 p, sigma(x, y) = (beta x, y)',
             ENDOBODY='''    g1_mul_absx(u, p);
    g1_mul_absx(t, u);
    ct_g1_copy(u, t);
    ct_fp_mul(w, p, S_BETA);
    ct_fp_copy(w + 1, p + 1);
    ct_fp_copy(w + 2, p + 2);'''),
        dict(G='g2', F='fp2', E='2', T='T_G2', TM='T_G2M', ZERO='S_ZERO2', ONE='S_ONE2', B='S_B2M', SG='10',
             ENDO='Scott: psi(p) = x p = -|x| p',
             ENDOBODY='''    g2_mul_absx(u, p);
    ct_fp2_conj(w, p);
    ct_fp2_mul(w, w, S_PSIX);
    ct_fp2_conj(w + 2, p + 2);
    ct_fp2_mul(w + 2, w + 2, S_PSIY);
    ct_fp2_conj(w + 4, p + 4);''')]
out = head + '\n// Subgroup-check temps.\nconst T_SG = 6560;\n'
for d in inst:
    s = T
    for k, v in d.items():
        s = s.replace('{' + k + '}', v)
    out += s
open(os.path.join(here, '../../../src-tl/crypto/bls12381_curve.tl'), 'w').write(out)

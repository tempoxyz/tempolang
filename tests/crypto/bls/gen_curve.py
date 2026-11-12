#!/usr/bin/env python3
# Generates src-tl/crypto/bls12381_curve.tl: the same projective point code
# for G1 (over Fp) and G2 (over Fp2) from one template.
import os
here = os.path.dirname(os.path.abspath(__file__))
T = open(os.path.join(here, 'curve_template.tl')).read()
head = open(os.path.join(here, 'curve_head.tl')).read()
inst = [dict(G='g1', F='fp', E='1', T='T_G1', TM='T_G1M', ZERO='S_ZERO', ONE='S_ONE', B='S_B1M'),
        dict(G='g2', F='fp2', E='2', T='T_G2', TM='T_G2M', ZERO='S_ZERO2', ONE='S_ONE2', B='S_B2M')]
out = head
for d in inst:
    s = T
    for k, v in d.items():
        s = s.replace('{' + k + '}', v)
    out += s
open(os.path.join(here, '../../../src-tl/crypto/bls12381_curve.tl'), 'w').write(out)

// BLS12-381 optimal ate pairing and MinSig verification in tl0.
//
// Miller loop over |x| = 0xd201000000010000 with T in Jacobian
// coordinates on the twist and Q affine; lines are evaluated at P as
// sparse Fp12 elements c0 + c1 v + c3 v w (scaled by Fp2 factors, which the
// final exponentiation kills). The loop does not conjugate for the negative
// x, matching py_ecc's pairing; blst/commonware's value is its conjugate
// (inverse), which gives the same answer in every product-of-pairings check.
// The final exponentiation is exact: (p^6 - 1)(p^2 + 1), then the hard part
// (p^4 - p^2 + 1)/r = c (x + p)(x^2 + p^2 - 1) + 1 with c = (x - 1)^2 / 3.
// Pairing inputs are public (verification), so this file may branch.

const T_ML = 640;
const T_FE = 720;
const T_VF = 800;
const PAIR_P = 900;
const PAIR_Q = 910;
const PAIR_T = 930;
const S_G2GEN = 108;

// The Miller loop accumulator is f (12 slots); lines go to l (12 slots).
fn ml_line_zero(l: u64) -> u64 {
    ct_fp12_zero(l);
    return 0;
}

// Doubling step on T (6 slots) with the tangent line at P into l.
fn ml_dbl(t: u64, l: u64, p: u64) -> u64 {
    let x = t;
    let y = t + 2;
    let z = t + 4;
    let a = T_ML;
    let b = T_ML + 2;
    let c = T_ML + 4;
    let d = T_ML + 6;
    let e = T_ML + 8;
    let f = T_ML + 10;
    let zz = T_ML + 12;
    let s = T_ML + 14;
    let z3 = T_ML + 16;
    ct_fp2_sqr(a, x);
    ct_fp2_sqr(b, y);
    ct_fp2_sqr(c, b);
    ct_fp2_add(d, x, b);
    ct_fp2_sqr(d, d);
    ct_fp2_sub(d, d, a);
    ct_fp2_sub(d, d, c);
    ct_fp2_add(d, d, d);
    ct_fp2_add(e, a, a);
    ct_fp2_add(e, e, a);
    ct_fp2_sqr(f, e);
    ct_fp2_sqr(zz, z);
    ct_fp2_mul(z3, y, z);
    ct_fp2_add(z3, z3, z3);
    // line: c0 = E X - 2B, c1 = -(E ZZ) xP, c3 = (Z3 ZZ) yP
    ml_line_zero(l);
    ct_fp2_mul(s, e, x);
    ct_fp2_sub(s, s, b);
    ct_fp2_sub(l, s, b);
    ct_fp2_mul(s, e, zz);
    ct_fp2_mulfp(s, s, p);
    ct_fp2_neg(l + 2, s);
    ct_fp2_mul(s, z3, zz);
    ct_fp2_mulfp(l + 8, s, p + 1);
    // X3 = F - 2D, Y3 = E (D - X3) - 8C, Z3 = 2YZ
    ct_fp2_sub(x, f, d);
    ct_fp2_sub(x, x, d);
    ct_fp2_sub(s, d, x);
    ct_fp2_mul(s, e, s);
    ct_fp2_add(c, c, c);
    ct_fp2_add(c, c, c);
    ct_fp2_add(c, c, c);
    ct_fp2_sub(y, s, c);
    ct_fp2_copy(z, z3);
    return 0;
}

// Mixed addition T += Q (Q affine, 4 slots) with the line through T, Q at P.
fn ml_add(t: u64, l: u64, q: u64, p: u64) -> u64 {
    let x = t;
    let y = t + 2;
    let z = t + 4;
    let zz = T_ML;
    let u2 = T_ML + 2;
    let s2 = T_ML + 4;
    let h = T_ML + 6;
    let r = T_ML + 8;
    let hh = T_ML + 10;
    let hhh = T_ML + 12;
    let v = T_ML + 14;
    let s = T_ML + 16;
    ct_fp2_sqr(zz, z);
    ct_fp2_mul(u2, q, zz);
    ct_fp2_mul(s2, q + 2, z);
    ct_fp2_mul(s2, s2, zz);
    ct_fp2_sub(h, u2, x);
    ct_fp2_sub(r, s2, y);
    ct_fp2_sqr(hh, h);
    ct_fp2_mul(hhh, h, hh);
    ct_fp2_mul(v, x, hh);
    // Z3 = Z H; Y*HHH before Y changes
    let yh = T_ML + 18;
    ct_fp2_mul(yh, y, hhh);
    // X3 = R^2 - HHH - 2V
    ct_fp2_sqr(x, r);
    ct_fp2_sub(x, x, hhh);
    ct_fp2_sub(x, x, v);
    ct_fp2_sub(x, x, v);
    // Y3 = R (V - X3) - Y HHH
    ct_fp2_sub(s, v, x);
    ct_fp2_mul(s, r, s);
    ct_fp2_sub(y, s, yh);
    // Z3 = Z H
    ct_fp2_mul(z, z, h);
    // line: c0 = R xQ - yQ Z3, c1 = -R xP, c3 = Z3 yP
    ml_line_zero(l);
    ct_fp2_mul(s, r, q);
    ct_fp2_mul(v, q + 2, z);
    ct_fp2_sub(l, s, v);
    ct_fp2_mulfp(s, r, p);
    ct_fp2_neg(l + 2, s);
    ct_fp2_mulfp(l + 8, z, p + 1);
    return 0;
}

// f = prod_i f_{|x|, Q_i}(P_i) for the n pairs at PAIR_P + 2i (affine G1)
// and PAIR_Q + 4i (affine G2).
fn miller_multi(f: u64, n: u64) -> u64 {
    let l = T_ML + 24;
    let i = 0;
    while i < n fuel 4 {
        ct_fp2_copy(PAIR_T + 6 * i, PAIR_Q + 4 * i);
        ct_fp2_copy(PAIR_T + 6 * i + 2, PAIR_Q + 4 * i + 2);
        ct_fp2_copy(PAIR_T + 6 * i + 4, S_ONE2);
        i = i + 1;
    }
    ct_fp12_one(f);
    let k = 63;
    while k > 0 fuel 63 {
        k = k - 1;
        let bit = (fe[K_ABSX * NL + k / LW] >> (k % LW)) & 1;
        ct_fp12_sqr(f, f);
        i = 0;
        while i < n fuel 4 {
            ml_dbl(PAIR_T + 6 * i, l, PAIR_P + 2 * i);
            ct_fp12_mul(f, f, l);
            if bit == 1 {
                ml_add(PAIR_T + 6 * i, l, PAIR_Q + 4 * i, PAIR_P + 2 * i);
                ct_fp12_mul(f, f, l);
            }
            i = i + 1;
        }
    }
    return 0;
}

// d = a^e, e a public raw exponent slot; bits nbits-1 .. 0 scanned.
fn fp12_pow(d: u64, a: u64, e: u64, nbits: u64) -> u64 {
    let r = T_FE;
    let b = T_FE + 12;
    ct_fp12_copy(b, a);
    ct_fp12_one(r);
    let k = nbits;
    while k > 0 fuel 392 {
        k = k - 1;
        ct_fp12_sqr(r, r);
        if ((fe[e * NL + k / LW] >> (k % LW)) & 1) == 1 {
            ct_fp12_mul(r, r, b);
        }
    }
    ct_fp12_copy(d, r);
    return 0;
}

// Number of significant bits of a raw slot.
fn fp_raw_bits(a: u64) -> u64 {
    let n = 0;
    let k = 0;
    while k < 392 fuel 392 {
        if ((fe[a * NL + k / LW] >> (k % LW)) & 1) == 1 {
            n = k + 1;
        }
        k = k + 1;
    }
    return n;
}

var pair_cbits: u64;
var pair_xbits: u64;

fn final_exp(d: u64, f: u64) -> u64 {
    let f2 = T_FE + 24;
    let a = T_FE + 36;
    let b = T_FE + 48;
    let t = T_FE + 60;
    // easy part: f^((p^6 - 1)(p^2 + 1))
    ct_fp12_inv(t, f);
    ct_fp12_conj(f2, f);
    ct_fp12_mul(f2, f2, t);
    ct_fp12_frob(t, f2, 2);
    ct_fp12_mul(f2, t, f2);
    // hard part
    fp12_pow(a, f2, K_C, pair_cbits);
    fp12_pow(b, a, K_ABSX, pair_xbits);
    ct_fp12_conj(b, b);
    ct_fp12_frob(t, a, 1);
    ct_fp12_mul(b, b, t);
    fp12_pow(a, b, K_ABSX, pair_xbits);
    fp12_pow(a, a, K_ABSX, pair_xbits);
    ct_fp12_frob(t, b, 2);
    ct_fp12_mul(a, a, t);
    ct_fp12_conj(t, b);
    ct_fp12_mul(a, a, t);
    ct_fp12_mul(d, a, f2);
    return 0;
}

// d = e(P, Q) for affine P (2 slots) and Q (4 slots), not infinity.
fn pairing(d: u64, p: u64, q: u64) -> u64 {
    ct_fp_copy(PAIR_P, p);
    ct_fp_copy(PAIR_P + 1, p + 1);
    ct_fp2_copy(PAIR_Q, q);
    ct_fp2_copy(PAIR_Q + 2, q + 2);
    miller_multi(T_VF, 1);
    final_exp(d, T_VF);
    return 0;
}

// MinSig verify: sig is a raw slot (48-byte compressed G1), pk two raw slots
// (96-byte compressed G2), h the affine G1 point H(m). Returns 1 if
// e(sig, g2) == e(H(m), pk), checked as e(-sig, g2) e(H(m), pk) == 1.
fn minsig_verify(sig: u64, pk: u64, h: u64) -> u64 {
    let s = T_VF + 12;
    let q = T_VF + 16;
    let w = T_VF + 24;
    if g1_decompress(s, sig) != 1 {
        return 0;
    }
    if g2_decompress(q, pk) != 1 {
        return 0;
    }
    ct_g1_from_affine(w, s);
    if g1_in_subgroup(w) == 0 {
        return 0;
    }
    ct_g2_from_affine(w, q);
    if g2_in_subgroup(w) == 0 {
        return 0;
    }
    ct_fp_copy(PAIR_P, s);
    ct_fp_neg(PAIR_P + 1, s + 1);
    ct_fp2_copy(PAIR_Q, S_G2GEN);
    ct_fp2_copy(PAIR_Q + 2, S_G2GEN + 2);
    ct_fp_copy(PAIR_P + 2, h);
    ct_fp_copy(PAIR_P + 3, h + 1);
    ct_fp2_copy(PAIR_Q + 4, q);
    ct_fp2_copy(PAIR_Q + 6, q + 2);
    miller_multi(T_VF, 2);
    final_exp(T_VF, T_VF);
    return ct_fp12_eq(T_VF, S_FP12ONE);
}

const S_FP12ONE = 960;

fn pairing_init() -> u64 {
    ct_fp_to_mont(S_G2GEN, K_G2X0);
    ct_fp_to_mont(S_G2GEN + 1, K_G2X1);
    ct_fp_to_mont(S_G2GEN + 2, K_G2Y0);
    ct_fp_to_mont(S_G2GEN + 3, K_G2Y1);
    ct_fp12_one(S_FP12ONE);
    pair_cbits = fp_raw_bits(K_C);
    pair_xbits = fp_raw_bits(K_ABSX);
    return 0;
}

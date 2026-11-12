// BLS12-381 scalar field Fr and threshold signature recovery in tl0.
//
// Fr (r = 0x73eda753...00000001, 255 bits) elements live in fe slots like
// Fp, but use only the low 10 limbs of 28 bits (limbs 10..13 are zero), in
// Montgomery form x * 2^280 mod r. A raw (from_mont) Fr slot is therefore a
// valid raw scalar slot for ct_g1_mul / ct_g2_mul.
//
// Threshold recovery follows commonware's bls12381 threshold scheme
// (Simplex bls12381_threshold, Mode::NonZeroCounter): participant i holds
// the share f(i + 1); partial signatures sigma_i = f(i + 1) H(m) in G1
// (MinSig) combine to f(0) H(m) = sum_i lambda_i sigma_i with the Lagrange
// coefficients at 0, lambda_i = prod_{j != i} x_j / (x_j - x_i). Indices
// and partial signatures are public, so recovery may branch.
//
//   fr_init()                      (called by h2c_init)
//   ct_fr_add/sub/mul(d, a, b), ct_fr_inv(d, a), ct_fr_to_mont/from_mont
//   fr_from_u64(d, v)              Montgomery Fr slot from a u64
//   th_lagrange0(n)                lambda_i at TH_LAM + i for x = th_x[i]
//   threshold_recover(d, n)        d (projective G1) = sum lambda_i sigma_i
//       with sigma_i affine at TH_SIG + 2 i; returns 0 on repeated or zero x
//   threshold_recover_bytes(d, n)  same from 48-byte compressed partials as
//       raw slots at TH_CSIG + i (participant index th_idx[i], x = idx + 1);
//       d gets the compressed recovered signature (raw slot). Returns 1 on
//       success, 0 on a bad encoding, a point outside G1 or repeated index.

const FRL = 10;
const FR_T = 1200;
const TH_ACC = 1230;
const TH_MAX = 256;
const TH_SIG = 2048;
const TH_LAM = 2600;
const TH_XS = 2900;
const TH_CSIG = 3200;

var rl: [u64; 14];
var frm: [u64; 14];
var frt: [u64; 14];
var th_x: [u64; 256];
var th_idx: [u64; 256];

fn fr_init() -> u64 {
    let i = 0;
    while i < 14 fuel 14 {
        rl[i] = fe[(H_K + HK_FR_R) * NL + i];
        i = i + 1;
    }
    return 0;
}

// frt -= r if frt >= r, into slot d (limbs 10..13 cleared).
// ct-public: d
fn ct_fr_reduce_t(d: u64) -> u64 {
    let b = 0;
    let i = 0;
    while i < FRL fuel 10 {
        let v = frt[i] + 268435456 - rl[i] - b;
        frm[i] = v & LMASK;
        b = 1 - (v >> LW);
        i = i + 1;
    }
    let m = wsub(0, b);
    let n = m ^ ALL1;
    i = 0;
    while i < FRL fuel 10 {
        fe[d * NL + i] = (frt[i] & m) | (frm[i] & n);
        i = i + 1;
    }
    while i < NL fuel 4 {
        fe[d * NL + i] = 0;
        i = i + 1;
    }
    return 0;
}

// ct-public: d a b
fn ct_fr_add(d: u64, a: u64, b: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < FRL fuel 10 {
        let v = fe[a * NL + i] + fe[b * NL + i] + c;
        frt[i] = v & LMASK;
        c = v >> LW;
        i = i + 1;
    }
    ct_fr_reduce_t(d);
    return 0;
}

// ct-public: d a b
fn ct_fr_sub(d: u64, a: u64, b: u64) -> u64 {
    let w = 0;
    let i = 0;
    while i < FRL fuel 10 {
        let v = fe[a * NL + i] + 268435456 - fe[b * NL + i] - w;
        frt[i] = v & LMASK;
        w = 1 - (v >> LW);
        i = i + 1;
    }
    let m = wsub(0, w) & LMASK;
    let c = 0;
    i = 0;
    while i < FRL fuel 10 {
        let v = frt[i] + (rl[i] & m) + c;
        fe[d * NL + i] = v & LMASK;
        c = v >> LW;
        i = i + 1;
    }
    while i < NL fuel 4 {
        fe[d * NL + i] = 0;
        i = i + 1;
    }
    return 0;
}

// Montgomery product d = a b / 2^280 mod r.
// ct-public: d a b
fn ct_fr_mul(d: u64, a: u64, b: u64) -> u64 {
    let ao = a * NL;
    let bo = b * NL;
    let acc = 0;
    let i = 0;
    while i < FRL fuel 10 {
        let j = 0;
        while j < i fuel 10 {
            acc = acc + fe[ao + j] * fe[bo + i - j] + frm[j] * rl[i - j];
            j = j + 1;
        }
        acc = acc + fe[ao + i] * fe[bo];
        let m = wmul(acc, FR_PINV) & LMASK;
        frm[i] = m;
        acc = (acc + m * rl[0]) >> LW;
        i = i + 1;
    }
    i = FRL;
    while i < 19 fuel 9 {
        let j = i - 9;
        while j < FRL fuel 10 {
            acc = acc + fe[ao + j] * fe[bo + i - j] + frm[j] * rl[i - j];
            j = j + 1;
        }
        frt[i - FRL] = acc & LMASK;
        acc = acc >> LW;
        i = i + 1;
    }
    frt[9] = acc;
    ct_fr_reduce_t(d);
    return 0;
}

// ct-public: d a
fn ct_fr_to_mont(d: u64, a: u64) -> u64 {
    ct_fr_mul(d, a, H_K + HK_FR_R2);
    return 0;
}

// ct-public: d a
fn ct_fr_from_mont(d: u64, a: u64) -> u64 {
    ct_fr_mul(d, a, S_RAW1);
    return 0;
}

// d = a^(r-2) (all 280 exponent bits scanned). Uses FR_T, FR_T+1.
// ct-public: d a
fn ct_fr_inv(d: u64, a: u64) -> u64 {
    ct_fr_to_mont(FR_T, S_RAW1);
    let i = 0;
    while i < FRL fuel 10 {
        let w = fe[(H_K + HK_FR_RM2) * NL + 9 - i];
        let k = 0;
        while k < LW fuel 28 {
            ct_fr_mul(FR_T, FR_T, FR_T);
            ct_fr_mul(FR_T + 1, FR_T, a);
            ct_fp_select(FR_T, (w >> (27 - k)) & 1, FR_T + 1, FR_T);
            k = k + 1;
        }
        i = i + 1;
    }
    ct_fp_copy(d, FR_T);
    return 0;
}

fn fr_from_u64(d: u64, v: u64) -> u64 {
    fp_zero_raw(d);
    fe[d * NL] = v & LMASK;
    fe[d * NL + 1] = (v >> 28) & LMASK;
    fe[d * NL + 2] = v >> 56;
    ct_fr_to_mont(d, d);
    return 0;
}

// Lagrange coefficients at 0 for x = th_x[0..n] into TH_LAM + i.
fn th_lagrange0(n: u64) -> u64 {
    if n > TH_MAX {
        return 0;
    }
    let i = 0;
    while i < n fuel 256 {
        if th_x[i] == 0 {
            return 0;
        }
        fr_from_u64(TH_XS + i, th_x[i]);
        i = i + 1;
    }
    let num = FR_T + 2;
    let den = FR_T + 3;
    let t = FR_T + 4;
    i = 0;
    while i < n fuel 256 {
        ct_fr_to_mont(num, S_RAW1);
        ct_fp_copy(den, num);
        let j = 0;
        while j < n fuel 256 {
            if j != i {
                if th_x[j] == th_x[i] {
                    return 0;
                }
                ct_fr_mul(num, num, TH_XS + j);
                ct_fr_sub(t, TH_XS + j, TH_XS + i);
                ct_fr_mul(den, den, t);
            }
            j = j + 1;
        }
        ct_fr_inv(den, den);
        ct_fr_mul(TH_LAM + i, num, den);
        i = i + 1;
    }
    return 1;
}

// d = k p (projective) for a public raw scalar slot k (256 bits scanned).
fn g1_mul_pub(d: u64, p: u64, k: u64) -> u64 {
    let acc = TH_ACC + 6;
    let b = TH_ACC + 9;
    ct_g1_copy(b, p);
    ct_g1_set_inf(acc);
    let i = 256;
    while i > 0 fuel 256 {
        i = i - 1;
        ct_g1_dbl(acc, acc);
        if ((fe[k * NL + i / LW] >> (i % LW)) & 1) == 1 {
            ct_g1_add(acc, acc, b);
        }
    }
    ct_g1_copy(d, acc);
    return 0;
}

fn threshold_recover(d: u64, n: u64) -> u64 {
    if th_lagrange0(n) == 0 {
        return 0;
    }
    let s = TH_ACC;
    let k = TH_ACC + 3;
    let q = TH_ACC + 4;
    ct_g1_set_inf(s);
    let i = 0;
    while i < n fuel 256 {
        ct_fr_from_mont(k, TH_LAM + i);
        ct_g1_from_affine(q, TH_SIG + 2 * i);
        g1_mul_pub(q, q, k);
        ct_g1_add(s, s, q);
        i = i + 1;
    }
    ct_g1_copy(d, s);
    return 1;
}

fn threshold_recover_bytes(d: u64, n: u64) -> u64 {
    if n > TH_MAX {
        return 0;
    }
    let w = TH_ACC + 12;
    let i = 0;
    while i < n fuel 256 {
        if g1_decompress(TH_SIG + 2 * i, TH_CSIG + i) != 1 {
            return 0;
        }
        ct_g1_from_affine(w, TH_SIG + 2 * i);
        if g1_in_subgroup(w) == 0 {
            return 0;
        }
        th_x[i] = th_idx[i] + 1;
        i = i + 1;
    }
    if threshold_recover(w, n) == 0 {
        return 0;
    }
    let inf = ct_g1_to_affine(TH_ACC + 16, w);
    g1_compress(d, TH_ACC + 16, inf);
    return 1;
}


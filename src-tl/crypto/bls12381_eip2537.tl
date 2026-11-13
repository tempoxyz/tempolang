// EIP-2537 (Prague) BLS12-381 precompiles over byte buffers, in tl0.
//
// Build after every bls12381_*.tl file including bls12381_h2c_g2_consts.tl
// and bls12381_h2c_g2.tl (and crypto/sha256.tl); call bls2537_init() once
// (it runs bls_init/curve_init/pairing_init/h2c_init when h2c_init has not
// run yet, then h2g_init).
//
//   bls2537_call(op, in, n, out)   op = precompile address 0x0b..0x11; the
//       n input bytes at arena address in; writes the output at out and
//       returns its length (128, 256 or 32), or 0 on failure with ep_err:
//       1 bad input length, 2 bad field element (top 16 bytes not zero or
//       value >= p), 3 point not on its curve, 4 point not in the r-order
//       subgroup (MSM and pairing inputs only), 5 unknown op.
//   eip2537_k(op, n)               the pair count k of the gas formulas (n /
//       160, 288 or 384 for G1MSM, G2MSM, PAIRING; 1 otherwise)
//   ep_g1add/ep_g1msm/ep_g2add/ep_g2msm/ep_pairing/ep_map_g1/ep_map_g2
//       (in, n, out), the same per precompile.
//
// Encodings are EIP-2537's: an Fp element is 64 bytes big-endian with 16
// zero top bytes, Fp2 is c0 || c1, points are uncompressed x || y, and the
// point at infinity is all zeros. Inputs are public, so this file branches.
// MSM (vartime, after the subgroup test): GLV/GLS endomorphism split and
// interleaved width-4 wNAF (Straus) in batches, see the MSM section.
//
// Slots: E_T..E_T+39 temps, E_A..E_A+29 points, E_WIN.. the 16-entry window
// table of ep_g1_mul / ep_g2_mul (3500..3719), and the MSM tables and temps
// EM_TAB..EM_PP+5 (3900..6245), all owned by this file.

const E_T = 3500;
const E_A = 3540;
const E_ACC = 3546;
const E_PT = 3552;
const E_TMP = 3558;
const E_F = 3570;
const E_F2 = 3582;
const E_WIN = 3600;

var ep_err: u64;

fn bls2537_init() -> u64 {
    if h2c_ready == 0 {
        bls_init();
        curve_init();
        pairing_init();
        h2c_init();
    }
    if h2g_ready == 0 {
        h2g_init();
    }
    return 0;
}

// 64-byte Fp at addr into Montgomery slot d; 0 on a bad encoding.
fn ep_fp_in(d: u64, addr: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        if load8(addr + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    fp_raw_from_bytes(d, addr + 16, 48);
    if fp_raw_gt(K_P, d) == 0 {
        return 0;
    }
    ct_fp_to_mont(d, d);
    return 1;
}

// Montgomery slot a as a 64-byte Fp at addr.
fn ep_fp_out(addr: u64, a: u64) -> u64 {
    ct_fp_from_mont(E_T, a);
    let i = 0;
    while i < 16 fuel 16 {
        store8(addr + i, 0);
        i = i + 1;
    }
    let j = 0;
    while j < 48 fuel 48 {
        let bit = (47 - j) * 8;
        let li = bit / BFP_LW;
        let sh = bit % BFP_LW;
        let v = fe[E_T * NL + li] >> sh;
        if sh > 20 && li < 13 {
            v = v | (fe[E_T * NL + li + 1] << (BFP_LW - sh));
        }
        store8(addr + 16 + j, v & 255);
        j = j + 1;
    }
    return 0;
}

fn ep_zero(addr: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 256 {
        store8(addr + i, 0);
        i = i + 1;
    }
    return 0;
}

// 128-byte G1 point at addr into projective d (3 slots); 0 with ep_err set
// on a bad element or a point off the curve.
fn ep_g1_in(d: u64, addr: u64) -> u64 {
    let a = E_T + 1;
    if ep_fp_in(a, addr) == 0 || ep_fp_in(a + 1, addr + 64) == 0 {
        ep_err = 2;
        return 0;
    }
    if ct_fp_is_zero(a) == 1 && ct_fp_is_zero(a + 1) == 1 {
        ct_g1_set_inf(d);
        return 1;
    }
    if g1_on_curve(a) == 0 {
        ep_err = 3;
        return 0;
    }
    ct_g1_from_affine(d, a);
    return 1;
}

fn ep_g1_out(addr: u64, p: u64) -> u64 {
    let a = E_T + 3;
    if ct_g1_to_affine(a, p) == 1 {
        return ep_zero(addr, 128);
    }
    ep_fp_out(addr, a);
    ep_fp_out(addr + 64, a + 1);
    return 0;
}

// 256-byte G2 point at addr into projective d (6 slots).
fn ep_g2_in(d: u64, addr: u64) -> u64 {
    let a = E_T + 5;
    let i = 0;
    while i < 4 fuel 4 {
        if ep_fp_in(a + i, addr + 64 * i) == 0 {
            ep_err = 2;
            return 0;
        }
        i = i + 1;
    }
    if ct_fp2_eq(a, S_ZERO2) == 1 && ct_fp2_eq(a + 2, S_ZERO2) == 1 {
        ct_g2_set_inf(d);
        return 1;
    }
    if g2_on_curve(a) == 0 {
        ep_err = 3;
        return 0;
    }
    ct_g2_from_affine(d, a);
    return 1;
}

fn ep_g2_out(addr: u64, p: u64) -> u64 {
    let a = E_T + 9;
    if ct_g2_to_affine(a, p) == 1 {
        return ep_zero(addr, 256);
    }
    let i = 0;
    while i < 4 fuel 4 {
        ep_fp_out(addr + 64 * i, a + i);
        i = i + 1;
    }
    return 0;
}

fn ep_g1add(inp: u64, n: u64, out: u64) -> u64 {
    if n != 256 {
        ep_err = 1;
        return 0;
    }
    if ep_g1_in(E_A, inp) == 0 || ep_g1_in(E_PT, inp + 128) == 0 {
        return 0;
    }
    ct_g1_add(E_A, E_A, E_PT);
    ep_g1_out(out, E_A);
    return 128;
}

fn ep_g2add(inp: u64, n: u64, out: u64) -> u64 {
    if n != 512 {
        ep_err = 1;
        return 0;
    }
    if ep_g2_in(E_A, inp) == 0 || ep_g2_in(E_PT, inp + 256) == 0 {
        return 0;
    }
    ct_g2_add(E_A, E_A, E_PT);
    ep_g2_out(out, E_A);
    return 256;
}

// E_TMP = k p for the public 32-byte big-endian scalar at s; p projective
// G1 at E_PT. 4-bit fixed window over E_WIN + 3 j = j p.
fn ep_g1_mul(s: u64) -> u64 {
    ct_g1_set_inf(E_WIN);
    ct_g1_copy(E_WIN + 3, E_PT);
    let j = 2;
    while j < 16 fuel 14 {
        ct_g1_add(E_WIN + 3 * j, E_WIN + 3 * (j - 1), E_PT);
        j = j + 1;
    }
    let acc = E_TMP;
    ct_g1_set_inf(acc);
    let started = 0;
    let i = 0;
    while i < 64 fuel 64 {
        let b = load8(s + i / 2);
        let w = b & 15;
        if (i & 1) == 0 {
            w = b >> 4;
        }
        if started == 1 {
            ct_g1_dbl(acc, acc);
            ct_g1_dbl(acc, acc);
            ct_g1_dbl(acc, acc);
            ct_g1_dbl(acc, acc);
        }
        if w != 0 {
            ct_g1_add(acc, acc, E_WIN + 3 * w);
            started = 1;
        }
        i = i + 1;
    }
    return 0;
}

fn ep_g2_mul(s: u64) -> u64 {
    ct_g2_set_inf(E_WIN);
    ct_g2_copy(E_WIN + 6, E_PT);
    let j = 2;
    while j < 16 fuel 14 {
        ct_g2_add(E_WIN + 6 * j, E_WIN + 6 * (j - 1), E_PT);
        j = j + 1;
    }
    let acc = E_TMP;
    ct_g2_set_inf(acc);
    let started = 0;
    let i = 0;
    while i < 64 fuel 64 {
        let b = load8(s + i / 2);
        let w = b & 15;
        if (i & 1) == 0 {
            w = b >> 4;
        }
        if started == 1 {
            ct_g2_dbl(acc, acc);
            ct_g2_dbl(acc, acc);
            ct_g2_dbl(acc, acc);
            ct_g2_dbl(acc, acc);
        }
        if w != 0 {
            ct_g2_add(acc, acc, E_WIN + 6 * w);
            started = 1;
        }
        i = i + 1;
    }
    return 0;
}

// ---- MSM (vartime; inputs are public). Each scalar is reduced mod r
// (points are subgroup-checked first), then split with an endomorphism:
//   G1: k = k0 + k1 x^2 (base-x^2 digits, each < 2^128), x^2 P = -sigma(P)
//       = (beta x, -y);
//   G2: k = d0 + d1 |x| + d2 |x|^2 + d3 |x|^3 (base-|x| digits, each
//       < 2^64), |x| Q = -psi(Q), so the points are Q, -psi(Q), psi^2(Q),
//       -psi^3(Q).
// Digits are valid because r = x^4 - x^2 + 1 > k. Every (point, digit)
// term gets a width-4 wNAF and a table of P, 3P, 5P, 7P; the terms of a
// batch share one doubling chain (Straus). Batches hold EM_G1T / EM_G2T
// terms and are summed into EM_TOT.
// Slots: EM_TAB 3900..6203 (tables, 12 slots per G1 term, 24 per G2
// term), EM_2P..EM_PP+5 = 6210..6245 temps (owned by this file).
// Multiprecision scratch em_w (32-bit limbs, little-endian): K at 0
// (9 limbs), Q at 10, RM at 20, DG at 30, r at 90, x^2 at 100, |x| at 110.

const EM_TAB = 3900;
const EM_2P = 6210;
const EM_NEG = 6216;
const EM_ACC = 6222;
const EM_TOT = 6228;
const EM_PSI = 6234;
const EM_PP = 6240;
const EM_G1T = 192;
const EM_G2T = 96;
const EM_NS = 130;
const EM_K = 0;
const EM_Q = 10;
const EM_RM = 20;
const EM_DG = 30;
const EM_R = 90;
const EM_X2 = 100;
const EM_X = 110;
const EM_M32 = 4294967295;

var em_w: [u64; 128];
var em_naf: [u64; 24960];
var em_nt: u64;
var em_top: u64;
var em_ready: u64;

fn em_setup() -> u64 {
    if em_ready == 1 {
        return 0;
    }
    em_w[EM_R] = 1;
    em_w[EM_R + 1] = 4294967295;
    em_w[EM_R + 2] = 4294859774;
    em_w[EM_R + 3] = 1404937218;
    em_w[EM_R + 4] = 161601541;
    em_w[EM_R + 5] = 859428872;
    em_w[EM_R + 6] = 698187080;
    em_w[EM_R + 7] = 1944954707;
    em_w[EM_R + 8] = 0;
    em_w[EM_X2] = 0;
    em_w[EM_X2 + 1] = 1;
    em_w[EM_X2 + 2] = 107522;
    em_w[EM_X2 + 3] = 2890245121;
    em_w[EM_X2 + 4] = 0;
    em_w[EM_X] = 65536;
    em_w[EM_X + 1] = 3523280896;
    em_w[EM_X + 2] = 0;
    em_w[EM_X + 3] = 0;
    em_w[EM_X + 4] = 0;
    em_ready = 1;
    return 0;
}

// 1 if em_w[a..a+n] >= em_w[b..b+n].
fn em_ge(a: u64, b: u64, n: u64) -> u64 {
    let i = n;
    while i > 0 fuel 16 {
        i = i - 1;
        let x = em_w[a + i];
        let y = em_w[b + i];
        if x != y {
            if x > y {
                return 1;
            }
            return 0;
        }
    }
    return 1;
}

// em_w[a..a+n] -= em_w[b..b+n] (no underflow by the caller).
fn em_sub(a: u64, b: u64, n: u64) -> u64 {
    let br = 0;
    let i = 0;
    while i < n fuel 16 {
        let t = em_w[a + i] + 4294967296 - em_w[b + i] - br;
        em_w[a + i] = t & EM_M32;
        br = 1 - (t >> 32);
        i = i + 1;
    }
    return 0;
}

fn em_is_zero(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16 {
        if em_w[a + i] != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn em_cp(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 16 {
        em_w[d + i] = em_w[s + i];
        i = i + 1;
    }
    return 0;
}

// K = the 32-byte big-endian scalar at s, mod r.
fn em_load(s: u64) -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        let b = s + 28 - 4 * i;
        em_w[EM_K + i] = (load8(b) << 24) | (load8(b + 1) << 16) | (load8(b + 2) << 8) | load8(b + 3);
        i = i + 1;
    }
    em_w[EM_K + 8] = 0;
    while em_ge(EM_K, EM_R, 9) == 1 fuel 3 {
        em_sub(EM_K, EM_R, 9);
    }
    return 0;
}

// Q = K / den, RM = K mod den, den 5 limbs (< 2^129); binary long division.
fn em_divmod(den: u64) -> u64 {
    let i = 0;
    while i < 9 fuel 9 {
        em_w[EM_Q + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < 5 fuel 5 {
        em_w[EM_RM + i] = 0;
        i = i + 1;
    }
    let top = 9;
    while top > 0 fuel 9 {
        if em_w[EM_K + top - 1] != 0 {
            break;
        }
        top = top - 1;
    }
    let b = top * 32;
    while b > 0 fuel 288 {
        b = b - 1;
        let c = (em_w[EM_K + b / 32] >> (b % 32)) & 1;
        let j = 0;
        while j < 5 fuel 5 {
            let t = (em_w[EM_RM + j] << 1) | c;
            c = t >> 32;
            em_w[EM_RM + j] = t & EM_M32;
            j = j + 1;
        }
        if em_ge(EM_RM, den, 5) == 1 {
            em_sub(EM_RM, den, 5);
            em_w[EM_Q + b / 32] = em_w[EM_Q + b / 32] | (1 << (b % 32));
        }
    }
    return 0;
}

// Width-4 wNAF of em_w[src..src+5] (consumed) into em_naf at term t:
// entry 0, or 2 m + s for the digit (-1)^s m, m in 1, 3, 5, 7. Returns 0
// for a zero digit (no term).
fn em_naf_term(src: u64, t: u64) -> u64 {
    if em_is_zero(src, 5) == 1 {
        return 0;
    }
    let base = t * EM_NS;
    let i = 0;
    while i < EM_NS fuel 130 {
        em_naf[base + i] = 0;
        i = i + 1;
    }
    i = 0;
    while em_is_zero(src, 5) == 0 fuel 130 {
        let lo = em_w[src];
        if (lo & 1) == 1 {
            let m = lo & 15;
            if m < 8 {
                em_naf[base + i] = 2 * m;
                em_w[src] = lo - m;
            } else {
                em_naf[base + i] = 2 * (16 - m) + 1;
                let c = 16 - m;
                let j = 0;
                while j < 5 fuel 5 {
                    let s = em_w[src + j] + c;
                    em_w[src + j] = s & EM_M32;
                    c = s >> 32;
                    j = j + 1;
                }
            }
        }
        let j = 0;
        while j < 5 fuel 5 {
            let v = em_w[src + j] >> 1;
            if j < 4 {
                v = v | ((em_w[src + j + 1] & 1) << 31);
            }
            em_w[src + j] = v;
            j = j + 1;
        }
        i = i + 1;
    }
    if i - 1 > em_top {
        em_top = i - 1;
    }
    return 1;
}

// Table P, 3P, 5P, 7P of term t from projective p.
fn em_g1_table(t: u64, p: u64) -> u64 {
    let b = EM_TAB + 12 * t;
    ct_g1_copy(b, p);
    ct_g1_dbl(EM_2P, p);
    ct_g1_add(b + 3, b, EM_2P);
    ct_g1_add(b + 6, b + 3, EM_2P);
    ct_g1_add(b + 9, b + 6, EM_2P);
    return 0;
}

fn em_g2_table(t: u64, p: u64) -> u64 {
    let b = EM_TAB + 24 * t;
    ct_g2_copy(b, p);
    ct_g2_dbl(EM_2P, p);
    ct_g2_add(b + 6, b, EM_2P);
    ct_g2_add(b + 12, b + 6, EM_2P);
    ct_g2_add(b + 18, b + 12, EM_2P);
    return 0;
}

// EM_TOT += sum of the batch's terms (one shared doubling chain).
fn em_g1_flush() -> u64 {
    if em_nt == 0 {
        return 0;
    }
    let started = 0;
    let i = em_top + 1;
    while i > 0 fuel 131 {
        i = i - 1;
        if started == 1 {
            ct_g1_dbl(EM_ACC, EM_ACC);
        }
        let t = 0;
        while t < em_nt fuel 192 {
            let e = em_naf[t * EM_NS + i];
            if e != 0 {
                let q = EM_TAB + 12 * t + 3 * (e >> 2);
                if (e & 1) == 1 {
                    ct_g1_neg(EM_NEG, q);
                    q = EM_NEG;
                }
                if started == 0 {
                    ct_g1_copy(EM_ACC, q);
                    started = 1;
                } else {
                    ct_g1_add(EM_ACC, EM_ACC, q);
                }
            }
            t = t + 1;
        }
    }
    if started == 1 {
        ct_g1_add(EM_TOT, EM_TOT, EM_ACC);
    }
    em_nt = 0;
    em_top = 0;
    return 0;
}

fn em_g2_flush() -> u64 {
    if em_nt == 0 {
        return 0;
    }
    let started = 0;
    let i = em_top + 1;
    while i > 0 fuel 131 {
        i = i - 1;
        if started == 1 {
            ct_g2_dbl(EM_ACC, EM_ACC);
        }
        let t = 0;
        while t < em_nt fuel 96 {
            let e = em_naf[t * EM_NS + i];
            if e != 0 {
                let q = EM_TAB + 24 * t + 6 * (e >> 2);
                if (e & 1) == 1 {
                    ct_g2_neg(EM_NEG, q);
                    q = EM_NEG;
                }
                if started == 0 {
                    ct_g2_copy(EM_ACC, q);
                    started = 1;
                } else {
                    ct_g2_add(EM_ACC, EM_ACC, q);
                }
            }
            t = t + 1;
        }
    }
    if started == 1 {
        ct_g2_add(EM_TOT, EM_TOT, EM_ACC);
    }
    em_nt = 0;
    em_top = 0;
    return 0;
}

// Terms for the subgroup-checked projective G1 point at E_PT (Z = 1) and
// the scalar at s.
fn em_g1_terms(s: u64) -> u64 {
    em_load(s);
    if em_is_zero(EM_K, 9) == 1 {
        return 0;
    }
    if em_nt + 2 > EM_G1T {
        em_g1_flush();
    }
    em_divmod(EM_X2);
    em_cp(EM_DG, EM_RM, 5);
    if em_naf_term(EM_DG, em_nt) == 1 {
        em_g1_table(em_nt, E_PT);
        em_nt = em_nt + 1;
    }
    em_cp(EM_DG, EM_Q, 5);
    if em_naf_term(EM_DG, em_nt) == 1 {
        ct_fp_mul(EM_PP, E_PT, H2G_K + H2K_BETA);
        ct_fp_neg(EM_PP + 1, E_PT + 1);
        ct_fp_copy(EM_PP + 2, E_PT + 2);
        em_g1_table(em_nt, EM_PP);
        em_nt = em_nt + 1;
    }
    return 0;
}

fn em_g2_terms(s: u64) -> u64 {
    em_load(s);
    if em_is_zero(EM_K, 9) == 1 {
        return 0;
    }
    if em_nt + 4 > EM_G2T {
        em_g2_flush();
    }
    ct_g2_copy(EM_PSI, E_PT);
    let j = 0;
    while j < 4 fuel 4 {
        if j < 3 {
            em_divmod(EM_X);
            em_cp(EM_DG, EM_RM, 5);
            em_cp(EM_K, EM_Q, 9);
        } else {
            em_cp(EM_DG, EM_K, 5);
        }
        if j > 0 {
            g2_psi(EM_PSI, EM_PSI);
        }
        if em_naf_term(EM_DG, em_nt) == 1 {
            if (j & 1) == 1 {
                ct_g2_neg(EM_PP, EM_PSI);
                em_g2_table(em_nt, EM_PP);
            } else {
                em_g2_table(em_nt, EM_PSI);
            }
            em_nt = em_nt + 1;
        }
        j = j + 1;
    }
    return 0;
}

fn ep_g1msm(inp: u64, n: u64, out: u64) -> u64 {
    if n == 0 || n % 160 != 0 {
        ep_err = 1;
        return 0;
    }
    em_setup();
    let k = n / 160;
    ct_g1_set_inf(EM_TOT);
    em_nt = 0;
    em_top = 0;
    let i = 0;
    while i < k fuel 1000000 {
        let a = inp + 160 * i;
        if ep_g1_in(E_PT, a) == 0 {
            return 0;
        }
        if g1_is_inf(E_PT) == 0 {
            if g1_in_g1(E_PT) == 0 {
                ep_err = 4;
                return 0;
            }
            em_g1_terms(a + 128);
        }
        i = i + 1;
    }
    em_g1_flush();
    ep_g1_out(out, EM_TOT);
    return 128;
}

fn ep_g2msm(inp: u64, n: u64, out: u64) -> u64 {
    if n == 0 || n % 288 != 0 {
        ep_err = 1;
        return 0;
    }
    em_setup();
    let k = n / 288;
    ct_g2_set_inf(EM_TOT);
    em_nt = 0;
    em_top = 0;
    let i = 0;
    while i < k fuel 1000000 {
        let a = inp + 288 * i;
        if ep_g2_in(E_PT, a) == 0 {
            return 0;
        }
        if g2_is_inf(E_PT) == 0 {
            if g2_in_g2(E_PT) == 0 {
                ep_err = 4;
                return 0;
            }
            em_g2_terms(a + 256);
        }
        i = i + 1;
    }
    em_g2_flush();
    ep_g2_out(out, EM_TOT);
    return 256;
}


// Pairs are checked and collected 4 at a time into PAIR_P / PAIR_Q (the
// Miller loop's capacity); f accumulates the Miller values, then one final
// exponentiation. Pairs with an infinity point contribute 1.
fn ep_pairing(inp: u64, n: u64, out: u64) -> u64 {
    if n == 0 || n % 384 != 0 {
        ep_err = 1;
        return 0;
    }
    let k = n / 384;
    ct_fp12_one(E_F);
    let cnt = 0;
    let i = 0;
    while i < k fuel 1000000 {
        let a = inp + 384 * i;
        if ep_g1_in(E_A, a) == 0 {
            return 0;
        }
        let pinf = g1_is_inf(E_A);
        if pinf == 0 && g1_in_g1(E_A) == 0 {
            ep_err = 4;
            return 0;
        }
        ct_fp_copy(PAIR_P + 2 * cnt, E_T + 1);
        ct_fp_copy(PAIR_P + 2 * cnt + 1, E_T + 2);
        if ep_g2_in(E_PT, a + 128) == 0 {
            return 0;
        }
        let qinf = g2_is_inf(E_PT);
        if qinf == 0 && g2_in_g2(E_PT) == 0 {
            ep_err = 4;
            return 0;
        }
        if pinf == 0 && qinf == 0 {
            ct_fp2_copy(PAIR_Q + 4 * cnt, E_T + 5);
            ct_fp2_copy(PAIR_Q + 4 * cnt + 2, E_T + 7);
            cnt = cnt + 1;
            if cnt == 4 {
                miller_multi(E_F2, 4);
                ct_fp12_mul(E_F, E_F, E_F2);
                cnt = 0;
            }
        }
        i = i + 1;
    }
    if cnt > 0 {
        miller_multi(E_F2, cnt);
        ct_fp12_mul(E_F, E_F, E_F2);
    }
    final_exp(E_F, E_F);
    ep_zero(out, 32);
    store8(out + 31, ct_fp12_eq(E_F, S_FP12ONE));
    return 32;
}

fn ep_map_g1(inp: u64, n: u64, out: u64) -> u64 {
    if n != 64 {
        ep_err = 1;
        return 0;
    }
    if ep_fp_in(E_T + 20, inp) == 0 {
        ep_err = 2;
        return 0;
    }
    map_to_curve_g1(E_T + 22, E_T + 20);
    ct_g1_from_affine(E_A, E_T + 22);
    g1_mul_u64_pub(E_A, E_A, H_EFF_G1);
    ep_g1_out(out, E_A);
    return 128;
}

fn ep_map_g2(inp: u64, n: u64, out: u64) -> u64 {
    if n != 128 {
        ep_err = 1;
        return 0;
    }
    if ep_fp_in(E_T + 20, inp) == 0 || ep_fp_in(E_T + 21, inp + 64) == 0 {
        ep_err = 2;
        return 0;
    }
    h2g_map(E_T + 22, E_T + 20);
    ct_g2_from_affine(E_A, E_T + 22);
    h2g_clear(E_A, E_A);
    ep_g2_out(out, E_A);
    return 256;
}

fn eip2537_k(op: u64, n: u64) -> u64 {
    if op == 12 {
        return n / 160;
    }
    if op == 14 {
        return n / 288;
    }
    if op == 15 {
        return n / 384;
    }
    return 1;
}

fn bls2537_call(op: u64, inp: u64, n: u64, out: u64) -> u64 {
    ep_err = 0;
    if op == 11 {
        return ep_g1add(inp, n, out);
    }
    if op == 12 {
        return ep_g1msm(inp, n, out);
    }
    if op == 13 {
        return ep_g2add(inp, n, out);
    }
    if op == 14 {
        return ep_g2msm(inp, n, out);
    }
    if op == 15 {
        return ep_pairing(inp, n, out);
    }
    if op == 16 {
        return ep_map_g1(inp, n, out);
    }
    if op == 17 {
        return ep_map_g2(inp, n, out);
    }
    ep_err = 5;
    return 0;
}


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
// MSM is a per-point 4-bit fixed window (vartime) after the subgroup test.
//
// Slots: E_T..E_T+39 temps, E_A..E_A+29 points, E_WIN.. the 16-entry window
// table (3500..3719, owned by this file).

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

fn ep_g1msm(inp: u64, n: u64, out: u64) -> u64 {
    if n == 0 || n % 160 != 0 {
        ep_err = 1;
        return 0;
    }
    let k = n / 160;
    ct_g1_set_inf(E_ACC);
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
            ep_g1_mul(a + 128);
            ct_g1_add(E_ACC, E_ACC, E_TMP);
        }
        i = i + 1;
    }
    ep_g1_out(out, E_ACC);
    return 128;
}

fn ep_g2msm(inp: u64, n: u64, out: u64) -> u64 {
    if n == 0 || n % 288 != 0 {
        ep_err = 1;
        return 0;
    }
    let k = n / 288;
    let acc = E_ACC + 30;
    ct_g2_set_inf(acc);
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
            ep_g2_mul(a + 256);
            ct_g2_add(acc, acc, E_TMP);
        }
        i = i + 1;
    }
    ep_g2_out(out, acc);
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


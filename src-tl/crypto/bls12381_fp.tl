// BLS12-381 base field Fp (p = 0x1a0111ea...aaab, 381 bits) in tl0.
//
// An element is a slot of the global pool fe: 14 limbs of 28 bits, little
// endian, in Montgomery form (x * 2^392 mod p), always fully reduced (< p).
// 28-bit limbs make every product < 2^56, so a Montgomery column of up to
// 28 products plus carry fits a u64 without carry juggling (tl0 has no
// mulhi and traps on overflow). Every function that may see secret data is
// ct_: no branches, no division, fixed loops, mask selects.
//
// Slots 0..51 hold the raw constants of bls12381_consts.tl (K_*), then the
// Montgomery constants below; the higher layers own fixed temp ranges.

const NL = 14;
const LW = 28;
const LMASK = 268435455;
const ALL1 = 18446744073709551615;
const NSLOT = 8192;

const S_ONE = 52;
const S_ZERO = 53;
const S_B1M = 54;
const S_B31M = 55;
const S_B2M = 56;
const S_B32M = 58;
const S_RAW1 = 60;
const S_NEG1 = 61;
const S_GAM = 64;

// Fp temps (used only by the functions in this file).
const S_FPT = 112;

var fe: [u64; 114688];
var pl: [u64; 14];
var mm: [u64; 14];
var tt: [u64; 14];

// ct-public: d a
fn ct_fp_copy(d: u64, a: u64) -> u64 {
    let i = 0;
    while i < NL fuel 14 {
        fe[d * NL + i] = fe[a * NL + i];
        i = i + 1;
    }
    return 0;
}

// tt -= p if tt >= p, written to slot d.
// ct-public: d
fn ct_fp_reduce_tt(d: u64) -> u64 {
    let b = 0;
    let i = 0;
    while i < NL fuel 14 {
        let v = tt[i] + 268435456 - pl[i] - b;
        mm[i] = v & LMASK;
        b = 1 - (v >> LW);
        i = i + 1;
    }
    // b == 1: tt < p, keep tt.
    let m = wsub(0, b);
    let n = m ^ ALL1;
    i = 0;
    while i < NL fuel 14 {
        fe[d * NL + i] = (tt[i] & m) | (mm[i] & n);
        i = i + 1;
    }
    return 0;
}

// ct-public: d a b
fn ct_fp_add(d: u64, a: u64, b: u64) -> u64 {
    let c = 0;
    let i = 0;
    while i < NL fuel 14 {
        let v = fe[a * NL + i] + fe[b * NL + i] + c;
        tt[i] = v & LMASK;
        c = v >> LW;
        i = i + 1;
    }
    ct_fp_reduce_tt(d);
    return 0;
}

// ct-public: d a b
fn ct_fp_sub(d: u64, a: u64, b: u64) -> u64 {
    let w = 0;
    let i = 0;
    while i < NL fuel 14 {
        let v = fe[a * NL + i] + 268435456 - fe[b * NL + i] - w;
        tt[i] = v & LMASK;
        w = 1 - (v >> LW);
        i = i + 1;
    }
    // borrow: add p back.
    let m = wsub(0, w) & LMASK;
    let c = 0;
    i = 0;
    while i < NL fuel 14 {
        let v = tt[i] + (pl[i] & m) + c;
        fe[d * NL + i] = v & LMASK;
        c = v >> LW;
        i = i + 1;
    }
    return 0;
}

// ct-public: d a
fn ct_fp_neg(d: u64, a: u64) -> u64 {
    ct_fp_sub(d, S_ZERO, a);
    return 0;
}

// ct-public: d a
fn ct_fp_dbl(d: u64, a: u64) -> u64 {
    ct_fp_add(d, a, a);
    return 0;
}

// ct_fp_mul and ct_fp_sqr are generated straight-line code in
// bls12381_fpmul.tl (tests/crypto/bls/gen_fpmul.py).

// d = bit ? a : b (bit 0 or 1).
// ct-public: d a b
fn ct_fp_select(d: u64, bit: u64, a: u64, b: u64) -> u64 {
    let m = wsub(0, bit);
    let n = m ^ ALL1;
    let i = 0;
    while i < NL fuel 14 {
        fe[d * NL + i] = (fe[a * NL + i] & m) | (fe[b * NL + i] & n);
        i = i + 1;
    }
    return 0;
}

// 1 if a == b (limbwise; both reduced).
// ct-public: a b
fn ct_fp_eq(a: u64, b: u64) -> u64 {
    let x = 0;
    let i = 0;
    while i < NL fuel 14 {
        x = x | (fe[a * NL + i] ^ fe[b * NL + i]);
        i = i + 1;
    }
    // x < 2^28: x - 1 underflows (wraps) only when x == 0.
    return wsub(x, 1) >> 63;
}

// ct-public: a
fn ct_fp_is_zero(a: u64) -> u64 {
    return ct_fp_eq(a, S_ZERO);
}

// d = a^e, e a raw (non-Montgomery) exponent slot; all 392 bits scanned.
// Uses S_FPT, S_FPT+1.
// ct-public: d a e
fn ct_fp_pow(d: u64, a: u64, e: u64) -> u64 {
    ct_fp_copy(S_FPT, S_ONE);
    let i = 0;
    while i < NL fuel 14 {
        let w = fe[e * NL + 13 - i];
        let k = 0;
        while k < LW fuel 28 {
            ct_fp_sqr(S_FPT, S_FPT);
            ct_fp_mul(S_FPT + 1, S_FPT, a);
            ct_fp_select(S_FPT, (w >> (27 - k)) & 1, S_FPT + 1, S_FPT);
            k = k + 1;
        }
        i = i + 1;
    }
    ct_fp_copy(d, S_FPT);
    return 0;
}

// ct-public: d a
fn ct_fp_inv(d: u64, a: u64) -> u64 {
    ct_fp_pow(d, a, K_PM2);
    return 0;
}

// a^((p+1)/4): the square root of a when a is a square.
// ct-public: d a
fn ct_fp_sqrt_cand(d: u64, a: u64) -> u64 {
    ct_fp_pow(d, a, K_SQ);
    return 0;
}

// ct-public: d a
fn ct_fp_to_mont(d: u64, a: u64) -> u64 {
    ct_fp_mul(d, a, K_R2);
    return 0;
}

// ct-public: d a
fn ct_fp_from_mont(d: u64, a: u64) -> u64 {
    ct_fp_mul(d, a, S_RAW1);
    return 0;
}

// Raw slot compare: 1 if a > b (both raw or both Montgomery-decoded).
fn fp_raw_gt(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < NL fuel 14 {
        let x = fe[a * NL + 13 - i];
        let y = fe[b * NL + 13 - i];
        if x > y {
            return 1;
        }
        if x < y {
            return 0;
        }
        i = i + 1;
    }
    return 0;
}

fn fp_zero_raw(d: u64) -> u64 {
    let i = 0;
    while i < NL fuel 14 {
        fe[d * NL + i] = 0;
        i = i + 1;
    }
    return 0;
}

// x = x * 16 + h on a raw slot (h < 16).
fn fp_push_hex(d: u64, h: u64) -> u64 {
    let c = h;
    let i = 0;
    while i < NL fuel 14 {
        let v = fe[d * NL + i] * 16 + c;
        fe[d * NL + i] = v & LMASK;
        c = v >> LW;
        i = i + 1;
    }
    return 0;
}

fn hexval(c: u64) -> u64 {
    if c >= '0' && c <= '9' {
        return c - '0';
    }
    if c >= 'a' && c <= 'f' {
        return c - 'a' + 10;
    }
    if c >= 'A' && c <= 'F' {
        return c - 'A' + 10;
    }
    return 99;
}

// Raw value of constant K into slot d.
fn fp_load_k(d: u64, k: u64) -> u64 {
    fp_zero_raw(d);
    let i = 0;
    while i < 96 fuel 96 {
        fp_push_hex(d, hexval(bls_khex[k * 96 + i]));
        i = i + 1;
    }
    return 0;
}

// Print a raw slot as 96 hex chars (384 bits).
fn fp_put_hex_raw(a: u64) -> u64 {
    let i = 0;
    while i < 96 fuel 96 {
        let bit = (95 - i) * 4;
        let li = bit / LW;
        let sh = bit % LW;
        let v = fe[a * NL + li] >> sh;
        if sh > 24 && li < 13 {
            v = v | (fe[a * NL + li + 1] << (LW - sh));
        }
        let h = v & 15;
        if h < 10 {
            put('0' + h);
        } else {
            put('a' + h - 10);
        }
        i = i + 1;
    }
    return 0;
}

fn bls_init() -> u64 {
    let i = 0;
    while i < 14 fuel 14 {
        pl[i] = 0;
        i = i + 1;
    }
    pl[0] = PL0; pl[1] = PL1; pl[2] = PL2; pl[3] = PL3; pl[4] = PL4;
    pl[5] = PL5; pl[6] = PL6; pl[7] = PL7; pl[8] = PL8; pl[9] = PL9;
    pl[10] = PL10; pl[11] = PL11; pl[12] = PL12; pl[13] = PL13;
    i = 0;
    while i < K_COUNT fuel 64 {
        fp_load_k(i, i);
        i = i + 1;
    }
    fp_zero_raw(S_ZERO);
    fp_zero_raw(S_RAW1);
    fe[S_RAW1 * NL] = 1;
    ct_fp_to_mont(S_ONE, S_RAW1);
    ct_fp_to_mont(S_B1M, K_B1);
    ct_fp_to_mont(S_B31M, K_B31);
    ct_fp_copy(S_B2M, S_B1M);
    ct_fp_copy(S_B2M + 1, S_B1M);
    ct_fp_copy(S_B32M, S_B31M);
    ct_fp_copy(S_B32M + 1, S_B31M);
    ct_fp_to_mont(S_NEG1, K_PM1);
    i = 0;
    while i < 36 fuel 36 {
        ct_fp_to_mont(S_GAM + i, K_G1_0_0 + i);
        i = i + 1;
    }
    return 0;
}

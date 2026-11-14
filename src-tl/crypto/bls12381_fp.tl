// BLS12-381 base field Fp (p = 0x1a0111ea...aaab, 381 bits) in tl0.
//
// An element is a slot of the global pool fe: 6 limbs of 64 bits, little
// endian, in Montgomery form (x * 2^384 mod p), always fully reduced (< p).
// The products use the selfhost compiler's mulhi / adc / sbb / carry
// intrinsics (bls12381_fpmul.tl). Every function that may see secret data
// is ct_: no branches, no division, fixed loops, mask selects.
//
// A raw slot holds a plain (non-Montgomery) 384-bit value in the same 6
// limbs: scalars, compressed points (48 bytes, flags in the top bits of
// limb 5), constants before conversion.
//
// Slots 0..51 hold the raw constants of bls12381_consts.tl (K_*), then the
// Montgomery constants below; the higher layers own fixed temp ranges.

const NL = 6;
const BFP_LW = 64;
const ALL1 = 18446744073709551615;
const NSLOT = 13312;

const S_ONE = 52;
const S_ZERO = 53;
const S_B1M = 54;
const S_B31M = 55;
const S_B2M = 56;
const S_B32M = 58;
const S_RAW1 = 60;
const S_NEG1 = 61;
const S_GAM = 64;
// Endomorphism constants (bls_init): beta = gamma_{2,2} (a cube root of
// unity in Fp, sigma(x, y) = (beta x, y) on G1) and the psi coefficients
// 1/gamma_{1,2}, 1/gamma_{1,3} (psi(x, y) = (conj(x) / gamma_{1,2},
// conj(y) / gamma_{1,3}) on the twist).
const S_BETA = 114;
const S_PSIX = 116;
const S_PSIY = 118;

// Fp temps (used only by the functions in this file).
const S_FPT = 112;
// bls4: raw (p - 3) / 4 (fp2_sqrt), Montgomery 1/2, and the pow tables:
// BFP_TAB 6608..6623 (ct_fp_pow), BFP_PT 6624..6640 (fp_pow_pub).
const S_PM34 = 120;
const S_HALFM = 121;
const BFP_TAB = 6608;
const BFP_PT = 6624;
// Slots 12800..12807: bls12381_fpmul.tl's temps; 12808..12823:
// bls12381_h2c.tl's (H_XDP); 12824..13311 are free for drivers.

// The wide pool of the lazy-reduction paths (ct_fp2_mulw, ct_fpw2_*,
// ct_fp_redcw in bls12381_fpmul.tl): BFW_NSLOT slots of BFW_LIMBS limbs,
// each a two's complement integer. Ranges: 0..13 tower Fp6 (W6), 16..39
// tower Fp12 (W12), 40..79 pairing sparse line (BW_LN), 80..93 (BW_CY) the
// Miller doubling step, 96..99 bls12381_fpmul.tl's temps.
const BFW_LIMBS = 13;
const BFW_NSLOT = 100;

// bfp_fe_at: laid out right before fe (zeroed vars follow declaration
// order, 8-aligned), so fe starts at bufaddr(bfp_fe_at) + 8 and bfw at
// bufaddr(bfp_bfw_at) + 8; bls12381_jit.tl checks that before relying on it.
var bfp_fe_at: [u8; 8];
var fe: [u64; 79872];
var bfp_bfw_at: [u8; 8];
var bfw: [u64; 1300];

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

// ct_fp_mul, ct_fp_sqr, ct_fp_mul2, ct_fp_copy, ct_fp_select, ct_fp_add,
// ct_fp_addnr and ct_fp_sub are straight-line code in bls12381_fpmul.tl.

// 1 if a == b (limbwise; both reduced).
// ct-public: a b
fn ct_fp_eq(a: u64, b: u64) -> u64 {
    let x = 0;
    let i = 0;
    while i < NL fuel 6 {
        x = x | (fe[a * NL + i] ^ fe[b * NL + i]);
        i = i + 1;
    }
    // x | -x has its top bit set exactly when x != 0.
    return ((x | wsub(0, x)) >> 63) ^ 1;
}

// ct-public: a
fn ct_fp_is_zero(a: u64) -> u64 {
    return ct_fp_eq(a, S_ZERO);
}

// d = table[idx] for the 16 slots table..table+15, reading every entry
// (masked), so the address pattern does not depend on idx.
// ct-public: d table
fn ct_fp_lookup16(d: u64, table: u64, idx: u64) -> u64 {
    let r0 = 0;
    let r1 = 0;
    let r2 = 0;
    let r3 = 0;
    let r4 = 0;
    let r5 = 0;
    let j = 0;
    while j < 16 fuel 16 {
        let m = wsub(0, ((j ^ idx) | wsub(0, j ^ idx)) >> 63 ^ 1);
        let o = (table + j) * NL;
        r0 = r0 | (fe[o + 0] & m);
        r1 = r1 | (fe[o + 1] & m);
        r2 = r2 | (fe[o + 2] & m);
        r3 = r3 | (fe[o + 3] & m);
        r4 = r4 | (fe[o + 4] & m);
        r5 = r5 | (fe[o + 5] & m);
        j = j + 1;
    }
    let od = d * NL;
    fe[od + 0] = r0;
    fe[od + 1] = r1;
    fe[od + 2] = r2;
    fe[od + 3] = r3;
    fe[od + 4] = r4;
    fe[od + 5] = r5;
    return 0;
}

// d = a^e, e a raw (non-Montgomery) exponent slot; all 384 bits scanned
// in 96 fixed 4-bit windows (4 squarings, one masked table lookup and one
// multiplication each). Uses S_FPT, S_FPT+1 and BFP_TAB..BFP_TAB+15.
// ct-public: d a e
fn ct_fp_pow(d: u64, a: u64, e: u64) -> u64 {
    ct_fp_copy(BFP_TAB, S_ONE);
    ct_fp_copy(BFP_TAB + 1, a);
    let j = 2;
    while j < 16 fuel 14 {
        ct_fp_mul(BFP_TAB + j, BFP_TAB + j - 1, BFP_TAB + 1);
        j = j + 1;
    }
    ct_fp_copy(S_FPT, S_ONE);
    let i = 0;
    while i < NL fuel 6 {
        let wl = fe[e * NL + 5 - i];
        let k = 0;
        while k < 16 fuel 16 {
            let w = (wl >> (60 - 4 * k)) & 15;
            ct_fp_sqr(S_FPT, S_FPT);
            ct_fp_sqr(S_FPT, S_FPT);
            ct_fp_sqr(S_FPT, S_FPT);
            ct_fp_sqr(S_FPT, S_FPT);
            ct_fp_lookup16(S_FPT + 1, BFP_TAB, w);
            ct_fp_mul(S_FPT, S_FPT, S_FPT + 1);
            k = k + 1;
        }
        i = i + 1;
    }
    ct_fp_copy(d, S_FPT);
    return 0;
}

// d = a^e for public a and e (decompression, verification): 4-bit fixed
// windows with a direct table index, skipping zero windows and the leading
// squarings. Uses BFP_PT..BFP_PT+16; d may alias a.
fn fp_pow_pub_tl(d: u64, a: u64, e: u64) -> u64 {
    let acc = BFP_PT + 16;
    ct_fp_copy(BFP_PT + 1, a);
    let j = 2;
    while j < 16 fuel 14 {
        ct_fp_mul(BFP_PT + j, BFP_PT + j - 1, BFP_PT + 1);
        j = j + 1;
    }
    let started = 0;
    let i = 0;
    while i < 96 fuel 96 {
        let bp = (95 - i) * 4;
        let w = (fe[e * NL + bp / 64] >> (bp % 64)) & 15;
        if started == 1 {
            ct_fp_sqr(acc, acc);
            ct_fp_sqr(acc, acc);
            ct_fp_sqr(acc, acc);
            ct_fp_sqr(acc, acc);
            if w != 0 {
                ct_fp_mul(acc, acc, BFP_PT + w);
            }
        } else {
            if w != 0 {
                ct_fp_copy(acc, BFP_PT + w);
                started = 1;
            }
        }
        i = i + 1;
    }
    if started == 0 {
        ct_fp_copy(acc, S_ONE);
    }
    ct_fp_copy(d, acc);
    return 0;
}

// ct-public: d a
fn ct_fp_inv_tl(d: u64, a: u64) -> u64 {
    ct_fp_pow(d, a, K_PM2);
    return 0;
}

// a^((p+1)/4): the square root of a when a is a square.
// ct-public: d a
fn ct_fp_sqrt_cand_tl(d: u64, a: u64) -> u64 {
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
    while i < NL fuel 6 {
        let x = fe[a * NL + 5 - i];
        let y = fe[b * NL + 5 - i];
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
    while i < NL fuel 6 {
        fe[d * NL + i] = 0;
        i = i + 1;
    }
    return 0;
}

// x = x * 16 + h on a raw slot (h < 16; the top 4 bits fall off).
fn fp_push_hex(d: u64, h: u64) -> u64 {
    let c = h;
    let i = 0;
    while i < NL fuel 6 {
        let v = fe[d * NL + i];
        fe[d * NL + i] = (v << 4) | c;
        c = v >> 60;
        i = i + 1;
    }
    return 0;
}

// Byte j (little endian, j < 48) of raw slot a.
fn fp_raw_byte(a: u64, j: u64) -> u64 {
    return (fe[a * NL + j / 8] >> (8 * (j % 8))) & 255;
}

// Bit i (i < 384) of raw slot a.
fn fp_raw_bit(a: u64, i: u64) -> u64 {
    return (fe[a * NL + i / 64] >> (i % 64)) & 1;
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
        let h = (fe[a * NL + bit / 64] >> (bit % 64)) & 15;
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
    while i < BFP_K_COUNT fuel 64 {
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
    ct_fp_copy(S_PM34, K_SQ);
    fe[S_PM34 * NL] = fe[K_SQ * NL] - 1;
    ct_fp_add(S_HALFM, S_ONE, S_ONE);
    ct_fp_inv(S_HALFM, S_HALFM);
    ct_fp_copy(S_BETA, S_GAM + 16);
    ct_fp2_inv(S_PSIX, S_GAM + 4);
    ct_fp2_inv(S_PSIY, S_GAM + 6);
    return 0;
}

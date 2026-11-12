// P-256 (secp256r1) ECDSA verification in tl0, as Tempo verifies P256 and
// WebAuthn transaction signatures (crates/primitives/src/transaction/
// tt_signature.rs verify_p256_signature_internal: low-s, then aws-lc
// ECDSA_P256_SHA256_FIXED over an already-computed 32-byte digest) and as
// the RIP-7212 P256VERIFY precompile checks (r, s in [1, n-1], public key
// coordinates < p and on the curve; the point at infinity cannot be encoded).
//
// Hook: p256_verify(hash32, r32, s32, x32, y32) with arena addresses of
// big-endian 32-byte values; returns 0 valid, 2 invalid.
//
// Representation: a field element is a slot of the limb pool p2f, eight
// 32-bit limbs little-endian in u64 words, fully reduced. Fp and the scalar
// field share one Montgomery multiplication (CIOS, R = 2^256) parametrized by
// modulus slot and -m^-1 mod 2^32 (1 for p). Everything here works on
// public data, so it is variable-time and not ct_.
//
// Names are prefixed p2_ / P2_ so the file concatenates with rt.tl,
// sha256.tl, secp256k1.tl and the node.

const P2_M32 = 4294967295;
const P2_MINVP = 1;
const P2_MINVN = 3993025615;
const P2_LIMBS = 1024;

// Constant slots (field ones in Montgomery form where marked M).
const P2_P = 0;
const P2_N = 1;
const P2_ZERO = 2;
const P2_RRP = 3;
const P2_RRN = 4;
const P2_BM = 5;      // b, M
const P2_GXM = 6;     // Gx, M
const P2_GYM = 7;     // Gy, M
const P2_ONEP = 8;    // 1, M (R mod p)
const P2_ONEN = 9;    // 1, M mod n
const P2_NH = 10;     // floor(n / 2)
const P2_NM2 = 11;    // n - 2
const P2_PMN = 12;    // p - n

// Verification slots.
const P2_E = 16;
const P2_R = 17;
const P2_S = 18;
const P2_X = 19;
const P2_Y = 20;
const P2_W = 21;
const P2_U1 = 22;
const P2_U2 = 23;
const P2_T1 = 24;
const P2_T2 = 25;
const P2_T3 = 26;
const P2_XM = 27;
const P2_YM = 28;

// Points: three consecutive slots X, Y, Z (Jacobian, Montgomery); Z = 0 is
// the point at infinity.
const P2_PT = 32;     // point-op temporaries, 32..56
const P2_TAB = 64;    // 16 points i*G + j*Q at P2_TAB + 3 * (i + 4 * j)
const P2_ACC = 112;

var p2f: [u64; P2_LIMBS];
var p2_t: [u64; 9];
var p2_ready: u64;
var p2_nver: u64;

fn p2_set(d: u64, l0: u64, l1: u64, l2: u64, l3: u64, l4: u64, l5: u64, l6: u64, l7: u64) -> u64 {
    p2f[d * 8] = l0;
    p2f[d * 8 + 1] = l1;
    p2f[d * 8 + 2] = l2;
    p2f[d * 8 + 3] = l3;
    p2f[d * 8 + 4] = l4;
    p2f[d * 8 + 5] = l5;
    p2f[d * 8 + 6] = l6;
    p2f[d * 8 + 7] = l7;
    return 0;
}

fn p2_init() -> u64 {
    if p2_ready == 1 {
        return 0;
    }
    p2_set(P2_P, P2_M32, P2_M32, P2_M32, 0, 0, 0, 1, P2_M32);
    p2_set(P2_N, 0xfc632551, 0xf3b9cac2, 0xa7179e84, 0xbce6faad, P2_M32, P2_M32, 0, P2_M32);
    p2_set(P2_ZERO, 0, 0, 0, 0, 0, 0, 0, 0);
    p2_set(P2_RRP, 3, 0, P2_M32, 0xfffffffb, 0xfffffffe, P2_M32, 0xfffffffd, 4);
    p2_set(P2_RRN, 0xbe79eea2, 0x83244c95, 0x49bd6fa6, 0x4699799c, 0x2b6bec59, 0x2845b239, 0xf3d95620, 0x66e12d94);
    p2_set(P2_BM, 0x29c4bddf, 0xd89cdf62, 0x78843090, 0xacf005cd, 0xf7212ed6, 0xe5a220ab, 0x04874834, 0xdc30061d);
    p2_set(P2_GXM, 0x18a9143c, 0x79e730d4, 0x5fedb601, 0x75ba95fc, 0x77622510, 0x79fb732b, 0xa53755c6, 0x18905f76);
    p2_set(P2_GYM, 0xce95560a, 0xddf25357, 0xba19e45c, 0x8b4ab8e4, 0xdd21f325, 0xd2e88688, 0x25885d85, 0x8571ff18);
    p2_set(P2_ONEP, 1, 0, 0, P2_M32, P2_M32, P2_M32, 0xfffffffe, 0);
    p2_set(P2_ONEN, 0x039cdaaf, 0x0c46353d, 0x58e8617b, 0x43190552, 0, 0, P2_M32, 0);
    p2_set(P2_NH, 0x7e3192a8, 0x79dce561, 0xd38bcf42, 0xde737d56, P2_M32, 0x7fffffff, 0x80000000, 0x7fffffff);
    p2_set(P2_NM2, 0xfc63254f, 0xf3b9cac2, 0xa7179e84, 0xbce6faad, P2_M32, P2_M32, 0, P2_M32);
    p2_set(P2_PMN, 0x039cdaae, 0x0c46353d, 0x58e8617b, 0x43190553, 0, 0, 0, 0);
    p2_ready = 1;
    return 0;
}

// ---- limb helpers ----

fn p2_copy(d: u64, a: u64) -> u64 {
    p2f[d * 8 + 0] = p2f[a * 8 + 0];
    p2f[d * 8 + 1] = p2f[a * 8 + 1];
    p2f[d * 8 + 2] = p2f[a * 8 + 2];
    p2f[d * 8 + 3] = p2f[a * 8 + 3];
    p2f[d * 8 + 4] = p2f[a * 8 + 4];
    p2f[d * 8 + 5] = p2f[a * 8 + 5];
    p2f[d * 8 + 6] = p2f[a * 8 + 6];
    p2f[d * 8 + 7] = p2f[a * 8 + 7];
    return 0;
}

fn p2_iszero(a: u64) -> u64 {
    if (p2f[a * 8 + 0] | p2f[a * 8 + 1] | p2f[a * 8 + 2] | p2f[a * 8 + 3] | p2f[a * 8 + 4] | p2f[a * 8 + 5] | p2f[a * 8 + 6] | p2f[a * 8 + 7]) == 0 {
        return 1;
    }
    return 0;
}

fn p2_eq(a: u64, b: u64) -> u64 {
    if ((p2f[a * 8 + 0] ^ p2f[b * 8 + 0]) | (p2f[a * 8 + 1] ^ p2f[b * 8 + 1]) | (p2f[a * 8 + 2] ^ p2f[b * 8 + 2]) | (p2f[a * 8 + 3] ^ p2f[b * 8 + 3]) | (p2f[a * 8 + 4] ^ p2f[b * 8 + 4]) | (p2f[a * 8 + 5] ^ p2f[b * 8 + 5]) | (p2f[a * 8 + 6] ^ p2f[b * 8 + 6]) | (p2f[a * 8 + 7] ^ p2f[b * 8 + 7])) == 0 {
        return 1;
    }
    return 0;
}

// 1 if a < b as 256-bit integers.
fn p2_lt(a: u64, b: u64) -> u64 {
    let i = 8;
    while i > 0 fuel 8 {
        i = i - 1;
        let x = p2f[a * 8 + i];
        let y = p2f[b * 8 + i];
        if x < y {
            return 1;
        }
        if x > y {
            return 0;
        }
    }
    return 0;
}

// d = a + b mod m (a, b < m).
fn p2_add(d: u64, a: u64, b: u64, m: u64) -> u64 {
    let a0 = p2f[a * 8 + 0];
    let a1 = p2f[a * 8 + 1];
    let a2 = p2f[a * 8 + 2];
    let a3 = p2f[a * 8 + 3];
    let a4 = p2f[a * 8 + 4];
    let a5 = p2f[a * 8 + 5];
    let a6 = p2f[a * 8 + 6];
    let a7 = p2f[a * 8 + 7];
    let b0 = p2f[b * 8 + 0];
    let b1 = p2f[b * 8 + 1];
    let b2 = p2f[b * 8 + 2];
    let b3 = p2f[b * 8 + 3];
    let b4 = p2f[b * 8 + 4];
    let b5 = p2f[b * 8 + 5];
    let b6 = p2f[b * 8 + 6];
    let b7 = p2f[b * 8 + 7];
    let m0 = p2f[m * 8 + 0];
    let m1 = p2f[m * 8 + 1];
    let m2 = p2f[m * 8 + 2];
    let m3 = p2f[m * 8 + 3];
    let m4 = p2f[m * 8 + 4];
    let m5 = p2f[m * 8 + 5];
    let m6 = p2f[m * 8 + 6];
    let m7 = p2f[m * 8 + 7];
    let v = a0 + b0;
    let s0 = v & P2_M32;
    v = a1 + b1 + (v >> 32);
    let s1 = v & P2_M32;
    v = a2 + b2 + (v >> 32);
    let s2 = v & P2_M32;
    v = a3 + b3 + (v >> 32);
    let s3 = v & P2_M32;
    v = a4 + b4 + (v >> 32);
    let s4 = v & P2_M32;
    v = a5 + b5 + (v >> 32);
    let s5 = v & P2_M32;
    v = a6 + b6 + (v >> 32);
    let s6 = v & P2_M32;
    v = a7 + b7 + (v >> 32);
    let s7 = v & P2_M32;
    let hi = v >> 32;
    let w = 0;
    let r0 = wsub(wsub(s0, m0), w);
    w = r0 >> 63;
    let r1 = wsub(wsub(s1, m1), w);
    w = r1 >> 63;
    let r2 = wsub(wsub(s2, m2), w);
    w = r2 >> 63;
    let r3 = wsub(wsub(s3, m3), w);
    w = r3 >> 63;
    let r4 = wsub(wsub(s4, m4), w);
    w = r4 >> 63;
    let r5 = wsub(wsub(s5, m5), w);
    w = r5 >> 63;
    let r6 = wsub(wsub(s6, m6), w);
    w = r6 >> 63;
    let r7 = wsub(wsub(s7, m7), w);
    w = r7 >> 63;
    if hi == 1 || w == 0 {
        p2f[d * 8 + 0] = r0 & P2_M32;
        p2f[d * 8 + 1] = r1 & P2_M32;
        p2f[d * 8 + 2] = r2 & P2_M32;
        p2f[d * 8 + 3] = r3 & P2_M32;
        p2f[d * 8 + 4] = r4 & P2_M32;
        p2f[d * 8 + 5] = r5 & P2_M32;
        p2f[d * 8 + 6] = r6 & P2_M32;
        p2f[d * 8 + 7] = r7 & P2_M32;
        return 0;
    }
    p2f[d * 8 + 0] = s0;
    p2f[d * 8 + 1] = s1;
    p2f[d * 8 + 2] = s2;
    p2f[d * 8 + 3] = s3;
    p2f[d * 8 + 4] = s4;
    p2f[d * 8 + 5] = s5;
    p2f[d * 8 + 6] = s6;
    p2f[d * 8 + 7] = s7;
    return 0;
}


// d = a - b mod m (a, b < m).
fn p2_sub(d: u64, a: u64, b: u64, m: u64) -> u64 {
    let a0 = p2f[a * 8 + 0];
    let a1 = p2f[a * 8 + 1];
    let a2 = p2f[a * 8 + 2];
    let a3 = p2f[a * 8 + 3];
    let a4 = p2f[a * 8 + 4];
    let a5 = p2f[a * 8 + 5];
    let a6 = p2f[a * 8 + 6];
    let a7 = p2f[a * 8 + 7];
    let b0 = p2f[b * 8 + 0];
    let b1 = p2f[b * 8 + 1];
    let b2 = p2f[b * 8 + 2];
    let b3 = p2f[b * 8 + 3];
    let b4 = p2f[b * 8 + 4];
    let b5 = p2f[b * 8 + 5];
    let b6 = p2f[b * 8 + 6];
    let b7 = p2f[b * 8 + 7];
    let w = 0;
    let t0 = wsub(wsub(a0, b0), w);
    w = t0 >> 63;
    let t1 = wsub(wsub(a1, b1), w);
    w = t1 >> 63;
    let t2 = wsub(wsub(a2, b2), w);
    w = t2 >> 63;
    let t3 = wsub(wsub(a3, b3), w);
    w = t3 >> 63;
    let t4 = wsub(wsub(a4, b4), w);
    w = t4 >> 63;
    let t5 = wsub(wsub(a5, b5), w);
    w = t5 >> 63;
    let t6 = wsub(wsub(a6, b6), w);
    w = t6 >> 63;
    let t7 = wsub(wsub(a7, b7), w);
    w = t7 >> 63;
    if w == 0 {
        p2f[d * 8 + 0] = t0 & P2_M32;
        p2f[d * 8 + 1] = t1 & P2_M32;
        p2f[d * 8 + 2] = t2 & P2_M32;
        p2f[d * 8 + 3] = t3 & P2_M32;
        p2f[d * 8 + 4] = t4 & P2_M32;
        p2f[d * 8 + 5] = t5 & P2_M32;
        p2f[d * 8 + 6] = t6 & P2_M32;
        p2f[d * 8 + 7] = t7 & P2_M32;
        return 0;
    }
    let m0 = p2f[m * 8 + 0];
    let m1 = p2f[m * 8 + 1];
    let m2 = p2f[m * 8 + 2];
    let m3 = p2f[m * 8 + 3];
    let m4 = p2f[m * 8 + 4];
    let m5 = p2f[m * 8 + 5];
    let m6 = p2f[m * 8 + 6];
    let m7 = p2f[m * 8 + 7];
    let v = (t0 & P2_M32) + m0;
    p2f[d * 8] = v & P2_M32;
    v = (t1 & P2_M32) + m1 + (v >> 32);
    p2f[d * 8 + 1] = v & P2_M32;
    v = (t2 & P2_M32) + m2 + (v >> 32);
    p2f[d * 8 + 2] = v & P2_M32;
    v = (t3 & P2_M32) + m3 + (v >> 32);
    p2f[d * 8 + 3] = v & P2_M32;
    v = (t4 & P2_M32) + m4 + (v >> 32);
    p2f[d * 8 + 4] = v & P2_M32;
    v = (t5 & P2_M32) + m5 + (v >> 32);
    p2f[d * 8 + 5] = v & P2_M32;
    v = (t6 & P2_M32) + m6 + (v >> 32);
    p2f[d * 8 + 6] = v & P2_M32;
    v = (t7 & P2_M32) + m7 + (v >> 32);
    p2f[d * 8 + 7] = v & P2_M32;
    return 0;
}

// d = p2_t[0..9] (value < 2m) reduced once by m.
fn p2_fin(d: u64, m: u64) -> u64 {
    if p2_t[8] == 0 && p2_t[7] < p2f[m * 8 + 7] {
        p2f[d * 8 + 0] = p2_t[0];
        p2f[d * 8 + 1] = p2_t[1];
        p2f[d * 8 + 2] = p2_t[2];
        p2f[d * 8 + 3] = p2_t[3];
        p2f[d * 8 + 4] = p2_t[4];
        p2f[d * 8 + 5] = p2_t[5];
        p2f[d * 8 + 6] = p2_t[6];
        p2f[d * 8 + 7] = p2_t[7];
        return 0;
    }
    let w = 0;
    let r0 = wsub(wsub(p2_t[0], p2f[m * 8 + 0]), w);
    w = r0 >> 63;
    let r1 = wsub(wsub(p2_t[1], p2f[m * 8 + 1]), w);
    w = r1 >> 63;
    let r2 = wsub(wsub(p2_t[2], p2f[m * 8 + 2]), w);
    w = r2 >> 63;
    let r3 = wsub(wsub(p2_t[3], p2f[m * 8 + 3]), w);
    w = r3 >> 63;
    let r4 = wsub(wsub(p2_t[4], p2f[m * 8 + 4]), w);
    w = r4 >> 63;
    let r5 = wsub(wsub(p2_t[5], p2f[m * 8 + 5]), w);
    w = r5 >> 63;
    let r6 = wsub(wsub(p2_t[6], p2f[m * 8 + 6]), w);
    w = r6 >> 63;
    let r7 = wsub(wsub(p2_t[7], p2f[m * 8 + 7]), w);
    w = r7 >> 63;
    if p2_t[8] == 1 || w == 0 {
        p2f[d * 8 + 0] = r0 & P2_M32;
        p2f[d * 8 + 1] = r1 & P2_M32;
        p2f[d * 8 + 2] = r2 & P2_M32;
        p2f[d * 8 + 3] = r3 & P2_M32;
        p2f[d * 8 + 4] = r4 & P2_M32;
        p2f[d * 8 + 5] = r5 & P2_M32;
        p2f[d * 8 + 6] = r6 & P2_M32;
        p2f[d * 8 + 7] = r7 & P2_M32;
        return 0;
    }
    p2f[d * 8 + 0] = p2_t[0];
    p2f[d * 8 + 1] = p2_t[1];
    p2f[d * 8 + 2] = p2_t[2];
    p2f[d * 8 + 3] = p2_t[3];
    p2f[d * 8 + 4] = p2_t[4];
    p2f[d * 8 + 5] = p2_t[5];
    p2f[d * 8 + 6] = p2_t[6];
    p2f[d * 8 + 7] = p2_t[7];
    return 0;
}

// d = a * b * 2^-256 mod m (CIOS Montgomery, a, b < m, minv = -m^-1 mod 2^32).
// Each step is x * y + t + c with 32-bit x, y, t, c: at most 2^64 - 1.
fn p2_mont(d: u64, a: u64, b: u64, m: u64, minv: u64) -> u64 {
    let a0 = p2f[a * 8];
    let a1 = p2f[a * 8 + 1];
    let a2 = p2f[a * 8 + 2];
    let a3 = p2f[a * 8 + 3];
    let a4 = p2f[a * 8 + 4];
    let a5 = p2f[a * 8 + 5];
    let a6 = p2f[a * 8 + 6];
    let a7 = p2f[a * 8 + 7];
    let m0 = p2f[m * 8];
    let m1 = p2f[m * 8 + 1];
    let m2 = p2f[m * 8 + 2];
    let m3 = p2f[m * 8 + 3];
    let m4 = p2f[m * 8 + 4];
    let m5 = p2f[m * 8 + 5];
    let m6 = p2f[m * 8 + 6];
    let m7 = p2f[m * 8 + 7];
    let t0 = 0;
    let t1 = 0;
    let t2 = 0;
    let t3 = 0;
    let t4 = 0;
    let t5 = 0;
    let t6 = 0;
    let t7 = 0;
    let t8 = 0;
    let i = 0;
    while i < 8 fuel 8 {
        let bi = p2f[b * 8 + i];
        let v = t0 + a0 * bi;
        t0 = v & P2_M32;
        v = t1 + a1 * bi + (v >> 32);
        t1 = v & P2_M32;
        v = t2 + a2 * bi + (v >> 32);
        t2 = v & P2_M32;
        v = t3 + a3 * bi + (v >> 32);
        t3 = v & P2_M32;
        v = t4 + a4 * bi + (v >> 32);
        t4 = v & P2_M32;
        v = t5 + a5 * bi + (v >> 32);
        t5 = v & P2_M32;
        v = t6 + a6 * bi + (v >> 32);
        t6 = v & P2_M32;
        v = t7 + a7 * bi + (v >> 32);
        t7 = v & P2_M32;
        v = t8 + (v >> 32);
        t8 = v & P2_M32;
        let t9 = v >> 32;
        let q = wmul(t0, minv) & P2_M32;
        v = t0 + q * m0;
        v = t1 + q * m1 + (v >> 32);
        t0 = v & P2_M32;
        v = t2 + q * m2 + (v >> 32);
        t1 = v & P2_M32;
        v = t3 + q * m3 + (v >> 32);
        t2 = v & P2_M32;
        v = t4 + q * m4 + (v >> 32);
        t3 = v & P2_M32;
        v = t5 + q * m5 + (v >> 32);
        t4 = v & P2_M32;
        v = t6 + q * m6 + (v >> 32);
        t5 = v & P2_M32;
        v = t7 + q * m7 + (v >> 32);
        t6 = v & P2_M32;
        v = t8 + (v >> 32);
        t7 = v & P2_M32;
        t8 = t9 + (v >> 32);
        i = i + 1;
    }
    p2_t[0] = t0;
    p2_t[1] = t1;
    p2_t[2] = t2;
    p2_t[3] = t3;
    p2_t[4] = t4;
    p2_t[5] = t5;
    p2_t[6] = t6;
    p2_t[7] = t7;
    p2_t[8] = t8;
    return p2_fin(d, m);
}

fn p2_fmul(d: u64, a: u64, b: u64) -> u64 {
    return p2_mont(d, a, b, P2_P, P2_MINVP);
}

fn p2_fsqr(d: u64, a: u64) -> u64 {
    return p2_mont(d, a, a, P2_P, P2_MINVP);
}

fn p2_fadd(d: u64, a: u64, b: u64) -> u64 {
    return p2_add(d, a, b, P2_P);
}

fn p2_fsub(d: u64, a: u64, b: u64) -> u64 {
    return p2_sub(d, a, b, P2_P);
}

// d = a^-1 mod n for a in Montgomery form mod n (a^(n-2), variable time).
fn p2_sinv(d: u64, a: u64) -> u64 {
    let acc = P2_T3;
    p2_copy(acc, P2_ONEN);
    let i = 0;
    while i < 256 fuel 256 {
        let k = 255 - i;
        p2_mont(acc, acc, acc, P2_N, P2_MINVN);
        if p2_bit(P2_NM2, k) == 1 {
            p2_mont(acc, acc, a, P2_N, P2_MINVN);
        }
        i = i + 1;
    }
    p2_copy(d, acc);
    return 0;
}

fn p2_bit(a: u64, k: u64) -> u64 {
    return (p2f[a * 8 + (k >> 5)] >> (k & 31)) & 1;
}

// ---- points on y^2 = x^3 - 3x + b ----

fn p2_pt_inf(q: u64) -> u64 {
    p2_copy(q, P2_ONEP);
    p2_copy(q + 1, P2_ONEP);
    p2_copy(q + 2, P2_ZERO);
    return 0;
}

fn p2_pt_copy(q: u64, p: u64) -> u64 {
    p2_copy(q, p);
    p2_copy(q + 1, p + 1);
    p2_copy(q + 2, p + 2);
    return 0;
}

// q = 2p (dbl-2001-b, a = -3). Infinity stays infinity (Z3 = 2 Y Z); P-256
// has prime order, so no point has Y = 0.
fn p2_pt_dbl(q: u64, p: u64) -> u64 {
    let delta = P2_PT;
    let gamma = P2_PT + 1;
    let beta = P2_PT + 2;
    let alpha = P2_PT + 3;
    let t = P2_PT + 4;
    let u = P2_PT + 5;
    p2_fsqr(delta, p + 2);
    p2_fsqr(gamma, p + 1);
    p2_fmul(beta, p, gamma);
    p2_fsub(t, p, delta);
    p2_fadd(u, p, delta);
    p2_fmul(alpha, t, u);
    p2_fadd(t, alpha, alpha);
    p2_fadd(alpha, t, alpha);
    // Z3 = (Y + Z)^2 - gamma - delta
    p2_fadd(t, p + 1, p + 2);
    p2_fsqr(t, t);
    p2_fsub(t, t, gamma);
    p2_fsub(q + 2, t, delta);
    // X3 = alpha^2 - 8 beta
    p2_fadd(beta, beta, beta);
    p2_fadd(beta, beta, beta);
    p2_fsqr(t, alpha);
    p2_fsub(t, t, beta);
    p2_fsub(q, t, beta);
    // Y3 = alpha (4 beta - X3) - 8 gamma^2
    p2_fsub(u, beta, q);
    p2_fmul(u, u, alpha);
    p2_fsqr(gamma, gamma);
    p2_fadd(gamma, gamma, gamma);
    p2_fadd(gamma, gamma, gamma);
    p2_fadd(gamma, gamma, gamma);
    p2_fsub(q + 1, u, gamma);
    return 0;
}

// q = p1 + p2 (add-1998-cmo-2), branching on the special cases, mixed when
// p2 has Z = 1. q may alias p1 or p2.
fn p2_pt_add(q: u64, p1: u64, p2: u64) -> u64 {
    if p2_iszero(p1 + 2) == 1 {
        p2_pt_copy(q, p2);
        return 0;
    }
    if p2_iszero(p2 + 2) == 1 {
        p2_pt_copy(q, p1);
        return 0;
    }
    let z1z1 = P2_PT + 8;
    let z2z2 = P2_PT + 9;
    let u1 = P2_PT + 10;
    let u2 = P2_PT + 11;
    let s1 = P2_PT + 12;
    let s2 = P2_PT + 13;
    let h = P2_PT + 14;
    let r = P2_PT + 15;
    let h2 = P2_PT + 16;
    let h3 = P2_PT + 17;
    let v = P2_PT + 18;
    let x3 = P2_PT + 19;
    let w = P2_PT + 20;
    let mixed = p2_eq(p2 + 2, P2_ONEP);
    p2_fsqr(z1z1, p1 + 2);
    if mixed == 1 {
        p2_copy(u1, p1);
        p2_copy(s1, p1 + 1);
    } else {
        p2_fsqr(z2z2, p2 + 2);
        p2_fmul(u1, p1, z2z2);
        p2_fmul(s1, p1 + 1, p2 + 2);
        p2_fmul(s1, s1, z2z2);
    }
    p2_fmul(u2, p2, z1z1);
    p2_fmul(s2, p2 + 1, p1 + 2);
    p2_fmul(s2, s2, z1z1);
    p2_fsub(h, u2, u1);
    p2_fsub(r, s2, s1);
    if p2_iszero(h) == 1 {
        if p2_iszero(r) == 1 {
            p2_pt_dbl(q, p1);
            return 0;
        }
        p2_pt_inf(q);
        return 0;
    }
    p2_fsqr(h2, h);
    p2_fmul(h3, h, h2);
    p2_fmul(v, u1, h2);
    p2_fsqr(x3, r);
    p2_fsub(x3, x3, h3);
    p2_fsub(x3, x3, v);
    p2_fsub(x3, x3, v);
    if mixed == 1 {
        p2_fmul(q + 2, p1 + 2, h);
    } else {
        p2_fmul(w, p1 + 2, p2 + 2);
        p2_fmul(q + 2, w, h);
    }
    p2_fsub(w, v, x3);
    p2_fmul(w, w, r);
    p2_fmul(s1, s1, h3);
    p2_fsub(q + 1, w, s1);
    p2_copy(q, x3);
    return 0;
}

// P2_ACC = u1 * G + u2 * Q (u1, u2 plain scalars < n) with a joint 2-bit
// window over the table i * G + j * Q (Q at P2_TAB + 12, Z = 1).
fn p2_shamir(u1: u64, u2: u64) -> u64 {
    let g = P2_TAB + 3;
    let q = P2_TAB + 12;
    p2_pt_inf(P2_TAB);
    p2_copy(g, P2_GXM);
    p2_copy(g + 1, P2_GYM);
    p2_copy(g + 2, P2_ONEP);
    p2_pt_dbl(P2_TAB + 6, g);
    p2_pt_add(P2_TAB + 9, P2_TAB + 6, g);
    p2_pt_dbl(P2_TAB + 24, q);
    p2_pt_add(P2_TAB + 36, P2_TAB + 24, q);
    let j = 1;
    while j < 4 fuel 3 {
        let i = 1;
        while i < 4 fuel 3 {
            p2_pt_add(P2_TAB + 3 * (i + 4 * j), P2_TAB + 3 * (4 * j), P2_TAB + 3 * i);
            i = i + 1;
        }
        j = j + 1;
    }
    p2_pt_inf(P2_ACC);
    let k = 128;
    while k > 0 fuel 128 {
        k = k - 1;
        if p2_iszero(P2_ACC + 2) == 0 {
            p2_pt_dbl(P2_ACC, P2_ACC);
            p2_pt_dbl(P2_ACC, P2_ACC);
        }
        let d = p2_bit(u1, 2 * k) + 2 * p2_bit(u1, 2 * k + 1) + 4 * p2_bit(u2, 2 * k) + 8 * p2_bit(u2, 2 * k + 1);
        if d != 0 {
            p2_pt_add(P2_ACC, P2_ACC, P2_TAB + 3 * d);
        }
    }
    return 0;
}

// Big-endian 32 bytes at arena address a -> slot d.
fn p2_load(d: u64, a: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        let o = a + 28 - 4 * k;
        p2f[d * 8 + k] = (load8(o) << 24) | (load8(o + 1) << 16) | (load8(o + 2) << 8) | load8(o + 3);
        k = k + 1;
    }
    return 0;
}

// ECDSA verification on slots P2_E (digest), P2_R, P2_S, P2_X, P2_Y.
fn p2_verify_slots() -> u64 {
    p2_nver = p2_nver + 1;
    // Tempo: s > n/2 is rejected before the backend runs.
    if p2_lt(P2_NH, P2_S) == 1 {
        return 2;
    }
    if p2_iszero(P2_S) == 1 {
        return 2;
    }
    if p2_iszero(P2_R) == 1 || p2_lt(P2_R, P2_N) == 0 {
        return 2;
    }
    // Public key: uncompressed point with coordinates < p on the curve.
    if p2_lt(P2_X, P2_P) == 0 || p2_lt(P2_Y, P2_P) == 0 {
        return 2;
    }
    p2_fmul(P2_XM, P2_X, P2_RRP);
    p2_fmul(P2_YM, P2_Y, P2_RRP);
    p2_fsqr(P2_T1, P2_YM);
    p2_fsqr(P2_T2, P2_XM);
    p2_fmul(P2_T2, P2_T2, P2_XM);
    p2_fsub(P2_T2, P2_T2, P2_XM);
    p2_fsub(P2_T2, P2_T2, P2_XM);
    p2_fsub(P2_T2, P2_T2, P2_XM);
    p2_fadd(P2_T2, P2_T2, P2_BM);
    if p2_eq(P2_T1, P2_T2) == 0 {
        return 2;
    }
    // e = digest mod n (a 256-bit digest is used whole for a 256-bit order).
    if p2_lt(P2_E, P2_N) == 0 {
        p2_sub(P2_E, P2_E, P2_N, P2_N);
    }
    // w = s^-1 (Montgomery mod n); u1 = e w, u2 = r w come out plain.
    p2_mont(P2_W, P2_S, P2_RRN, P2_N, P2_MINVN);
    p2_sinv(P2_W, P2_W);
    p2_mont(P2_U1, P2_E, P2_W, P2_N, P2_MINVN);
    p2_mont(P2_U2, P2_R, P2_W, P2_N, P2_MINVN);
    let q = P2_TAB + 12;
    p2_copy(q, P2_XM);
    p2_copy(q + 1, P2_YM);
    p2_copy(q + 2, P2_ONEP);
    p2_shamir(P2_U1, P2_U2);
    if p2_iszero(P2_ACC + 2) == 1 {
        return 2;
    }
    // x(R) mod n == r without inverting Z: X == r Z^2, or (r + n) Z^2 when
    // r + n < p.
    p2_fsqr(P2_T1, P2_ACC + 2);
    p2_fmul(P2_T2, P2_R, P2_RRP);
    p2_fmul(P2_T2, P2_T2, P2_T1);
    if p2_eq(P2_T2, P2_ACC) == 1 {
        return 0;
    }
    if p2_lt(P2_R, P2_PMN) == 1 {
        p2_add(P2_T3, P2_R, P2_N, P2_P);
        p2_fmul(P2_T2, P2_T3, P2_RRP);
        p2_fmul(P2_T2, P2_T2, P2_T1);
        if p2_eq(P2_T2, P2_ACC) == 1 {
            return 0;
        }
    }
    return 2;
}

// Node hook: 0 valid, 2 invalid (never 1: the primitive is available).
fn p256_verify(hash32: u64, r32: u64, s32: u64, x32: u64, y32: u64) -> u64 {
    p2_init();
    p2_load(P2_E, hash32);
    p2_load(P2_R, r32);
    p2_load(P2_S, s32);
    p2_load(P2_X, x32);
    p2_load(P2_Y, y32);
    return p2_verify_slots();
}

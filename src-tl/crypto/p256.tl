// P-256 (secp256r1) ECDSA verification in tl0, as Tempo verifies P256 and
// WebAuthn transaction signatures (crates/primitives/src/transaction/
// tt_signature.rs verify_p256_signature_internal: low-s, then aws-lc
// ECDSA_P256_SHA256_FIXED over an already-computed 32-byte digest) and as
// the RIP-7212 P256VERIFY precompile checks (r, s in [1, n-1], public key
// coordinates < p and on the curve; the point at infinity cannot be encoded).
//
// Hooks (arena addresses of big-endian 32-byte values):
//   p256_verify(hash32, r32, s32, x32, y32): Tempo's rule (s <= n/2 first);
//     returns 0 valid, 2 invalid.
//   p256_verify_precompile(in_addr, n, out_addr): EIP-7951 P256VERIFY (the
//     0x100 precompile, RIP-7212 interface): exactly 160 bytes hash || r ||
//     s || qx || qy; r, s in [1, n-1], qx, qy < p, (qx, qy) on the curve (so
//     not (0, 0), the infinity encoding); no low-s rule; R' = u1 G + u2 Q
//     must not be infinity and x(R') == r (mod n). On success writes the
//     32-byte word 1 at out_addr and returns 32; otherwise writes nothing
//     and returns 0 (empty output). Gas and address gating are the caller's.
//
// Representation: a field element is a slot of the limb pool p2f, eight
// 32-bit limbs little-endian in u64 words, fully reduced. Fp elements are
// plain (not Montgomery): p2_fmul / p2_fsqr are generated straight-line
// (tests/crypto/p256/gen_unrolled.py) with NIST/Solinas reduction for
// p = 2^256 - 2^224 + 2^192 + 2^96 - 1. Scalars mod n use an unrolled
// Montgomery multiplication (p2_nmul, R = 2^256). Everything here works on
// public data, so it is variable-time and not ct_.
//
// u1 G + u2 Q: one pass of <= 257 doublings over two wNAF streams, window 8
// on the constant affine table G, 3G, ..., 127G (mixed additions) and
// window 5 on a per-call Jacobian table Q, 3Q, ..., 15Q; s^-1 uses a 4-bit
// fixed window over the public exponent n - 2. Doublings use p2_fmulk for
// the small multiples 3, 4 and 8. Field products are summed per column inside
// one expression, because tl0's stack code generator makes every store cost.
// Measured in CPU time on a loaded host (bench.py): ~610/s before this
// version, ~820/s now. p2_fmul ~200 ns and p2_fsqr ~135 ns; a doubling
// (~256 per verify) is about 60% of the time. Next: radix 2^26 limbs, whose
// products can be summed without splitting them into halves.
//
// Names are prefixed p2_ / P2_ so the file concatenates with rt.tl,
// sha256.tl, secp256k1.tl and the node.

const P2_M32 = 4294967295;
const P2_LIMBS = 4096;

// Constant slots (Fp plain; marked M: Montgomery form mod n).
const P2_P = 0;
const P2_N = 1;
const P2_ZERO = 2;
const P2_RRN = 4;
const P2_BM = 5;      // b
const P2_GXM = 6;     // Gx
const P2_GYM = 7;     // Gy
const P2_ONEP = 8;    // 1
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
const P2_QTAB = 64;   // 8 points (2j + 1) Q at P2_QTAB + 3 j, 64..87
const P2_QD = 90;     // 2Q
const P2_NEG = 96;    // the (possibly negated) point being added
const P2_ACC = 112;
const P2_ITAB = 120;  // a^j mod n, j < 16 (scalar inversion window)
const P2_GTAB = 256;  // constant affine odd multiples of G, 256..383

var p2f: [u64; P2_LIMBS];
var p2_naf: [u64; 528];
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
    p2_set(P2_RRN, 0xbe79eea2, 0x83244c95, 0x49bd6fa6, 0x4699799c, 0x2b6bec59, 0x2845b239, 0xf3d95620, 0x66e12d94);
    p2_set(P2_BM, 0x27d2604b, 0x3bce3c3e, 0xcc53b0f6, 0x651d06b0, 0x769886bc, 0xb3ebbd55, 0xaa3a93e7, 0x5ac635d8);
    p2_set(P2_GXM, 0xd898c296, 0xf4a13945, 0x2deb33a0, 0x77037d81, 0x63a440f2, 0xf8bce6e5, 0xe12c4247, 0x6b17d1f2);
    p2_set(P2_GYM, 0x37bf51f5, 0xcbb64068, 0x6b315ece, 0x2bce3357, 0x7c0f9e16, 0x8ee7eb4a, 0xfe1a7f9b, 0x4fe342e2);
    p2_set(P2_ONEP, 1, 0, 0, 0, 0, 0, 0, 0);
    p2_init_gtab();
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

// BEGIN GENERATED by tests/crypto/p256/gen_unrolled.py: do not edit by hand.

// d = a * b mod p (a, b < p).
fn p2_fmul(d: u64, a: u64, b: u64) -> u64 {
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
    let v = (a0 * b0 & P2_M32);
    let c0 = v & P2_M32;
    v = (a0 * b1 & P2_M32) + (a1 * b0 & P2_M32) + (a0 * b0 >> 32) + (v >> 32);
    let c1 = v & P2_M32;
    v = (a0 * b2 & P2_M32) + (a1 * b1 & P2_M32) + (a2 * b0 & P2_M32) + (a0 * b1 >> 32) + (a1 * b0 >> 32) + (v >> 32);
    let c2 = v & P2_M32;
    v = (a0 * b3 & P2_M32) + (a1 * b2 & P2_M32) + (a2 * b1 & P2_M32) + (a3 * b0 & P2_M32) + (a0 * b2 >> 32) + (a1 * b1 >> 32) + (a2 * b0 >> 32) + (v >> 32);
    let c3 = v & P2_M32;
    v = (a0 * b4 & P2_M32) + (a1 * b3 & P2_M32) + (a2 * b2 & P2_M32) + (a3 * b1 & P2_M32) + (a4 * b0 & P2_M32) + (a0 * b3 >> 32) + (a1 * b2 >> 32) + (a2 * b1 >> 32) + (a3 * b0 >> 32) + (v >> 32);
    let c4 = v & P2_M32;
    v = (a0 * b5 & P2_M32) + (a1 * b4 & P2_M32) + (a2 * b3 & P2_M32) + (a3 * b2 & P2_M32) + (a4 * b1 & P2_M32) + (a5 * b0 & P2_M32) + (a0 * b4 >> 32) + (a1 * b3 >> 32) + (a2 * b2 >> 32) + (a3 * b1 >> 32) + (a4 * b0 >> 32) + (v >> 32);
    let c5 = v & P2_M32;
    v = (a0 * b6 & P2_M32) + (a1 * b5 & P2_M32) + (a2 * b4 & P2_M32) + (a3 * b3 & P2_M32) + (a4 * b2 & P2_M32) + (a5 * b1 & P2_M32) + (a6 * b0 & P2_M32) + (a0 * b5 >> 32) + (a1 * b4 >> 32) + (a2 * b3 >> 32) + (a3 * b2 >> 32) + (a4 * b1 >> 32) + (a5 * b0 >> 32) + (v >> 32);
    let c6 = v & P2_M32;
    v = (a0 * b7 & P2_M32) + (a1 * b6 & P2_M32) + (a2 * b5 & P2_M32) + (a3 * b4 & P2_M32) + (a4 * b3 & P2_M32) + (a5 * b2 & P2_M32) + (a6 * b1 & P2_M32) + (a7 * b0 & P2_M32) + (a0 * b6 >> 32) + (a1 * b5 >> 32) + (a2 * b4 >> 32) + (a3 * b3 >> 32) + (a4 * b2 >> 32) + (a5 * b1 >> 32) + (a6 * b0 >> 32) + (v >> 32);
    let c7 = v & P2_M32;
    v = (a1 * b7 & P2_M32) + (a2 * b6 & P2_M32) + (a3 * b5 & P2_M32) + (a4 * b4 & P2_M32) + (a5 * b3 & P2_M32) + (a6 * b2 & P2_M32) + (a7 * b1 & P2_M32) + (a0 * b7 >> 32) + (a1 * b6 >> 32) + (a2 * b5 >> 32) + (a3 * b4 >> 32) + (a4 * b3 >> 32) + (a5 * b2 >> 32) + (a6 * b1 >> 32) + (a7 * b0 >> 32) + (v >> 32);
    let c8 = v & P2_M32;
    v = (a2 * b7 & P2_M32) + (a3 * b6 & P2_M32) + (a4 * b5 & P2_M32) + (a5 * b4 & P2_M32) + (a6 * b3 & P2_M32) + (a7 * b2 & P2_M32) + (a1 * b7 >> 32) + (a2 * b6 >> 32) + (a3 * b5 >> 32) + (a4 * b4 >> 32) + (a5 * b3 >> 32) + (a6 * b2 >> 32) + (a7 * b1 >> 32) + (v >> 32);
    let c9 = v & P2_M32;
    v = (a3 * b7 & P2_M32) + (a4 * b6 & P2_M32) + (a5 * b5 & P2_M32) + (a6 * b4 & P2_M32) + (a7 * b3 & P2_M32) + (a2 * b7 >> 32) + (a3 * b6 >> 32) + (a4 * b5 >> 32) + (a5 * b4 >> 32) + (a6 * b3 >> 32) + (a7 * b2 >> 32) + (v >> 32);
    let c10 = v & P2_M32;
    v = (a4 * b7 & P2_M32) + (a5 * b6 & P2_M32) + (a6 * b5 & P2_M32) + (a7 * b4 & P2_M32) + (a3 * b7 >> 32) + (a4 * b6 >> 32) + (a5 * b5 >> 32) + (a6 * b4 >> 32) + (a7 * b3 >> 32) + (v >> 32);
    let c11 = v & P2_M32;
    v = (a5 * b7 & P2_M32) + (a6 * b6 & P2_M32) + (a7 * b5 & P2_M32) + (a4 * b7 >> 32) + (a5 * b6 >> 32) + (a6 * b5 >> 32) + (a7 * b4 >> 32) + (v >> 32);
    let c12 = v & P2_M32;
    v = (a6 * b7 & P2_M32) + (a7 * b6 & P2_M32) + (a5 * b7 >> 32) + (a6 * b6 >> 32) + (a7 * b5 >> 32) + (v >> 32);
    let c13 = v & P2_M32;
    v = (a7 * b7 & P2_M32) + (a6 * b7 >> 32) + (a7 * b6 >> 32) + (v >> 32);
    let c14 = v & P2_M32;
    v = 0 + (a7 * b7 >> 32) + (v >> 32);
    let c15 = v & P2_M32;
    let cy = 0;
    v = wadd(c0 + c8 + c9, cy);
    v = wsub(v, c11);
    v = wsub(v, c12);
    v = wsub(v, c13);
    v = wsub(v, c14);
    let r0 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c1 + c9 + c10, cy);
    v = wsub(v, c12);
    v = wsub(v, c13);
    v = wsub(v, c14);
    v = wsub(v, c15);
    let r1 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c2 + c10 + c11, cy);
    v = wsub(v, c13);
    v = wsub(v, c14);
    v = wsub(v, c15);
    let r2 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c3 + c11 + c11 + c12 + c12 + c13, cy);
    v = wsub(v, c15);
    v = wsub(v, c8);
    v = wsub(v, c9);
    let r3 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c4 + c12 + c12 + c13 + c13 + c14, cy);
    v = wsub(v, c9);
    v = wsub(v, c10);
    let r4 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c5 + c13 + c13 + c14 + c14 + c15, cy);
    v = wsub(v, c10);
    v = wsub(v, c11);
    let r5 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c6 + c14 + c14 + c15 + c15 + c14 + c13, cy);
    v = wsub(v, c8);
    v = wsub(v, c9);
    let r6 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c7 + c15 + c15 + c15 + c8, cy);
    v = wsub(v, c10);
    v = wsub(v, c11);
    v = wsub(v, c12);
    v = wsub(v, c13);
    let r7 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    let t = cy;
    while t != 0 fuel 4 {
        v = wadd(r0, t);
        r0 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r1, cy);
        r1 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r2, cy);
        r2 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wsub(wadd(r3, cy), t);
        r3 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r4, cy);
        r4 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r5, cy);
        r5 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wsub(wadd(r6, cy), t);
        r6 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(wadd(r7, cy), t);
        r7 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        t = cy;
    }
    let w = 0;
    v = wsub(wsub(r0, 4294967295), w);
    let e0 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r1, 4294967295), w);
    let e1 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r2, 4294967295), w);
    let e2 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r3, 0), w);
    let e3 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r4, 0), w);
    let e4 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r5, 0), w);
    let e5 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r6, 1), w);
    let e6 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r7, 4294967295), w);
    let e7 = v & P2_M32;
    w = v >> 63;
    if w == 0 {
        p2f[d * 8 + 0] = e0;
        p2f[d * 8 + 1] = e1;
        p2f[d * 8 + 2] = e2;
        p2f[d * 8 + 3] = e3;
        p2f[d * 8 + 4] = e4;
        p2f[d * 8 + 5] = e5;
        p2f[d * 8 + 6] = e6;
        p2f[d * 8 + 7] = e7;
        return 0;
    }
    p2f[d * 8 + 0] = r0;
    p2f[d * 8 + 1] = r1;
    p2f[d * 8 + 2] = r2;
    p2f[d * 8 + 3] = r3;
    p2f[d * 8 + 4] = r4;
    p2f[d * 8 + 5] = r5;
    p2f[d * 8 + 6] = r6;
    p2f[d * 8 + 7] = r7;
    return 0;
}

// d = a * a mod p.
fn p2_fsqr(d: u64, a: u64) -> u64 {
    let a0 = p2f[a * 8 + 0];
    let a1 = p2f[a * 8 + 1];
    let a2 = p2f[a * 8 + 2];
    let a3 = p2f[a * 8 + 3];
    let a4 = p2f[a * 8 + 4];
    let a5 = p2f[a * 8 + 5];
    let a6 = p2f[a * 8 + 6];
    let a7 = p2f[a * 8 + 7];
    let v = (a0 * a0 & P2_M32);
    let c0 = v & P2_M32;
    v = ((a0 * a1 & P2_M32) << 1) + (a0 * a0 >> 32) + (v >> 32);
    let c1 = v & P2_M32;
    v = ((a0 * a2 & P2_M32) << 1) + (a1 * a1 & P2_M32) + ((a0 * a1 >> 32) << 1) + (v >> 32);
    let c2 = v & P2_M32;
    v = ((a0 * a3 & P2_M32) << 1) + ((a1 * a2 & P2_M32) << 1) + ((a0 * a2 >> 32) << 1) + (a1 * a1 >> 32) + (v >> 32);
    let c3 = v & P2_M32;
    v = ((a0 * a4 & P2_M32) << 1) + ((a1 * a3 & P2_M32) << 1) + (a2 * a2 & P2_M32) + ((a0 * a3 >> 32) << 1) + ((a1 * a2 >> 32) << 1) + (v >> 32);
    let c4 = v & P2_M32;
    v = ((a0 * a5 & P2_M32) << 1) + ((a1 * a4 & P2_M32) << 1) + ((a2 * a3 & P2_M32) << 1) + ((a0 * a4 >> 32) << 1) + ((a1 * a3 >> 32) << 1) + (a2 * a2 >> 32) + (v >> 32);
    let c5 = v & P2_M32;
    v = ((a0 * a6 & P2_M32) << 1) + ((a1 * a5 & P2_M32) << 1) + ((a2 * a4 & P2_M32) << 1) + (a3 * a3 & P2_M32) + ((a0 * a5 >> 32) << 1) + ((a1 * a4 >> 32) << 1) + ((a2 * a3 >> 32) << 1) + (v >> 32);
    let c6 = v & P2_M32;
    v = ((a0 * a7 & P2_M32) << 1) + ((a1 * a6 & P2_M32) << 1) + ((a2 * a5 & P2_M32) << 1) + ((a3 * a4 & P2_M32) << 1) + ((a0 * a6 >> 32) << 1) + ((a1 * a5 >> 32) << 1) + ((a2 * a4 >> 32) << 1) + (a3 * a3 >> 32) + (v >> 32);
    let c7 = v & P2_M32;
    v = ((a1 * a7 & P2_M32) << 1) + ((a2 * a6 & P2_M32) << 1) + ((a3 * a5 & P2_M32) << 1) + (a4 * a4 & P2_M32) + ((a0 * a7 >> 32) << 1) + ((a1 * a6 >> 32) << 1) + ((a2 * a5 >> 32) << 1) + ((a3 * a4 >> 32) << 1) + (v >> 32);
    let c8 = v & P2_M32;
    v = ((a2 * a7 & P2_M32) << 1) + ((a3 * a6 & P2_M32) << 1) + ((a4 * a5 & P2_M32) << 1) + ((a1 * a7 >> 32) << 1) + ((a2 * a6 >> 32) << 1) + ((a3 * a5 >> 32) << 1) + (a4 * a4 >> 32) + (v >> 32);
    let c9 = v & P2_M32;
    v = ((a3 * a7 & P2_M32) << 1) + ((a4 * a6 & P2_M32) << 1) + (a5 * a5 & P2_M32) + ((a2 * a7 >> 32) << 1) + ((a3 * a6 >> 32) << 1) + ((a4 * a5 >> 32) << 1) + (v >> 32);
    let c10 = v & P2_M32;
    v = ((a4 * a7 & P2_M32) << 1) + ((a5 * a6 & P2_M32) << 1) + ((a3 * a7 >> 32) << 1) + ((a4 * a6 >> 32) << 1) + (a5 * a5 >> 32) + (v >> 32);
    let c11 = v & P2_M32;
    v = ((a5 * a7 & P2_M32) << 1) + (a6 * a6 & P2_M32) + ((a4 * a7 >> 32) << 1) + ((a5 * a6 >> 32) << 1) + (v >> 32);
    let c12 = v & P2_M32;
    v = ((a6 * a7 & P2_M32) << 1) + ((a5 * a7 >> 32) << 1) + (a6 * a6 >> 32) + (v >> 32);
    let c13 = v & P2_M32;
    v = (a7 * a7 & P2_M32) + ((a6 * a7 >> 32) << 1) + (v >> 32);
    let c14 = v & P2_M32;
    v = 0 + (a7 * a7 >> 32) + (v >> 32);
    let c15 = v & P2_M32;
    let cy = 0;
    v = wadd(c0 + c8 + c9, cy);
    v = wsub(v, c11);
    v = wsub(v, c12);
    v = wsub(v, c13);
    v = wsub(v, c14);
    let r0 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c1 + c9 + c10, cy);
    v = wsub(v, c12);
    v = wsub(v, c13);
    v = wsub(v, c14);
    v = wsub(v, c15);
    let r1 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c2 + c10 + c11, cy);
    v = wsub(v, c13);
    v = wsub(v, c14);
    v = wsub(v, c15);
    let r2 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c3 + c11 + c11 + c12 + c12 + c13, cy);
    v = wsub(v, c15);
    v = wsub(v, c8);
    v = wsub(v, c9);
    let r3 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c4 + c12 + c12 + c13 + c13 + c14, cy);
    v = wsub(v, c9);
    v = wsub(v, c10);
    let r4 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c5 + c13 + c13 + c14 + c14 + c15, cy);
    v = wsub(v, c10);
    v = wsub(v, c11);
    let r5 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c6 + c14 + c14 + c15 + c15 + c14 + c13, cy);
    v = wsub(v, c8);
    v = wsub(v, c9);
    let r6 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    v = wadd(c7 + c15 + c15 + c15 + c8, cy);
    v = wsub(v, c10);
    v = wsub(v, c11);
    v = wsub(v, c12);
    v = wsub(v, c13);
    let r7 = v & P2_M32;
    cy = wsub(v >> 32, (v >> 63) << 32);
    let t = cy;
    while t != 0 fuel 4 {
        v = wadd(r0, t);
        r0 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r1, cy);
        r1 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r2, cy);
        r2 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wsub(wadd(r3, cy), t);
        r3 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r4, cy);
        r4 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r5, cy);
        r5 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wsub(wadd(r6, cy), t);
        r6 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(wadd(r7, cy), t);
        r7 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        t = cy;
    }
    let w = 0;
    v = wsub(wsub(r0, 4294967295), w);
    let e0 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r1, 4294967295), w);
    let e1 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r2, 4294967295), w);
    let e2 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r3, 0), w);
    let e3 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r4, 0), w);
    let e4 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r5, 0), w);
    let e5 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r6, 1), w);
    let e6 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r7, 4294967295), w);
    let e7 = v & P2_M32;
    w = v >> 63;
    if w == 0 {
        p2f[d * 8 + 0] = e0;
        p2f[d * 8 + 1] = e1;
        p2f[d * 8 + 2] = e2;
        p2f[d * 8 + 3] = e3;
        p2f[d * 8 + 4] = e4;
        p2f[d * 8 + 5] = e5;
        p2f[d * 8 + 6] = e6;
        p2f[d * 8 + 7] = e7;
        return 0;
    }
    p2f[d * 8 + 0] = r0;
    p2f[d * 8 + 1] = r1;
    p2f[d * 8 + 2] = r2;
    p2f[d * 8 + 3] = r3;
    p2f[d * 8 + 4] = r4;
    p2f[d * 8 + 5] = r5;
    p2f[d * 8 + 6] = r6;
    p2f[d * 8 + 7] = r7;
    return 0;
}

// d = a + b mod p (a, b < p).
fn p2_fadd(d: u64, a: u64, b: u64) -> u64 {
    let v = 0;
    let w = 0;
    v = p2f[a * 8 + 0] + p2f[b * 8 + 0] + w;
    let r0 = v & P2_M32;
    w = v >> 32;
    v = p2f[a * 8 + 1] + p2f[b * 8 + 1] + w;
    let r1 = v & P2_M32;
    w = v >> 32;
    v = p2f[a * 8 + 2] + p2f[b * 8 + 2] + w;
    let r2 = v & P2_M32;
    w = v >> 32;
    v = p2f[a * 8 + 3] + p2f[b * 8 + 3] + w;
    let r3 = v & P2_M32;
    w = v >> 32;
    v = p2f[a * 8 + 4] + p2f[b * 8 + 4] + w;
    let r4 = v & P2_M32;
    w = v >> 32;
    v = p2f[a * 8 + 5] + p2f[b * 8 + 5] + w;
    let r5 = v & P2_M32;
    w = v >> 32;
    v = p2f[a * 8 + 6] + p2f[b * 8 + 6] + w;
    let r6 = v & P2_M32;
    w = v >> 32;
    v = p2f[a * 8 + 7] + p2f[b * 8 + 7] + w;
    let r7 = v & P2_M32;
    w = v >> 32;
    let x = 0;
    let cy = 0;
    x = wsub(wsub(r0, 4294967295), cy);
    let e0 = x & P2_M32;
    cy = x >> 63;
    x = wsub(wsub(r1, 4294967295), cy);
    let e1 = x & P2_M32;
    cy = x >> 63;
    x = wsub(wsub(r2, 4294967295), cy);
    let e2 = x & P2_M32;
    cy = x >> 63;
    x = wsub(wsub(r3, 0), cy);
    let e3 = x & P2_M32;
    cy = x >> 63;
    x = wsub(wsub(r4, 0), cy);
    let e4 = x & P2_M32;
    cy = x >> 63;
    x = wsub(wsub(r5, 0), cy);
    let e5 = x & P2_M32;
    cy = x >> 63;
    x = wsub(wsub(r6, 1), cy);
    let e6 = x & P2_M32;
    cy = x >> 63;
    x = wsub(wsub(r7, 4294967295), cy);
    let e7 = x & P2_M32;
    cy = x >> 63;
    if w == 1 || cy == 0 {
        p2f[d * 8 + 0] = e0;
        p2f[d * 8 + 1] = e1;
        p2f[d * 8 + 2] = e2;
        p2f[d * 8 + 3] = e3;
        p2f[d * 8 + 4] = e4;
        p2f[d * 8 + 5] = e5;
        p2f[d * 8 + 6] = e6;
        p2f[d * 8 + 7] = e7;
        return 0;
    }
    p2f[d * 8 + 0] = r0;
    p2f[d * 8 + 1] = r1;
    p2f[d * 8 + 2] = r2;
    p2f[d * 8 + 3] = r3;
    p2f[d * 8 + 4] = r4;
    p2f[d * 8 + 5] = r5;
    p2f[d * 8 + 6] = r6;
    p2f[d * 8 + 7] = r7;
    return 0;
}

// d = a - b mod p (a, b < p).
fn p2_fsub(d: u64, a: u64, b: u64) -> u64 {
    let v = 0;
    let w = 0;
    v = wsub(wsub(p2f[a * 8 + 0], p2f[b * 8 + 0]), w);
    let r0 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(p2f[a * 8 + 1], p2f[b * 8 + 1]), w);
    let r1 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(p2f[a * 8 + 2], p2f[b * 8 + 2]), w);
    let r2 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(p2f[a * 8 + 3], p2f[b * 8 + 3]), w);
    let r3 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(p2f[a * 8 + 4], p2f[b * 8 + 4]), w);
    let r4 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(p2f[a * 8 + 5], p2f[b * 8 + 5]), w);
    let r5 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(p2f[a * 8 + 6], p2f[b * 8 + 6]), w);
    let r6 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(p2f[a * 8 + 7], p2f[b * 8 + 7]), w);
    let r7 = v & P2_M32;
    w = v >> 63;
    if w == 0 {
        p2f[d * 8 + 0] = r0;
        p2f[d * 8 + 1] = r1;
        p2f[d * 8 + 2] = r2;
        p2f[d * 8 + 3] = r3;
        p2f[d * 8 + 4] = r4;
        p2f[d * 8 + 5] = r5;
        p2f[d * 8 + 6] = r6;
        p2f[d * 8 + 7] = r7;
        return 0;
    }
    v = r0 + 4294967295;
    p2f[d * 8] = v & P2_M32;
    v = r1 + 4294967295 + (v >> 32);
    p2f[d * 8 + 1] = v & P2_M32;
    v = r2 + 4294967295 + (v >> 32);
    p2f[d * 8 + 2] = v & P2_M32;
    v = r3 + 0 + (v >> 32);
    p2f[d * 8 + 3] = v & P2_M32;
    v = r4 + 0 + (v >> 32);
    p2f[d * 8 + 4] = v & P2_M32;
    v = r5 + 0 + (v >> 32);
    p2f[d * 8 + 5] = v & P2_M32;
    v = r6 + 1 + (v >> 32);
    p2f[d * 8 + 6] = v & P2_M32;
    v = r7 + 4294967295 + (v >> 32);
    p2f[d * 8 + 7] = v & P2_M32;
    return 0;
}

// d = a * k mod p for a small k (k <= 2^16).
fn p2_fmulk(d: u64, a: u64, k: u64) -> u64 {
    let v = p2f[a * 8] * k;
    let r0 = v & P2_M32;
    v = p2f[a * 8 + 1] * k + (v >> 32);
    let r1 = v & P2_M32;
    v = p2f[a * 8 + 2] * k + (v >> 32);
    let r2 = v & P2_M32;
    v = p2f[a * 8 + 3] * k + (v >> 32);
    let r3 = v & P2_M32;
    v = p2f[a * 8 + 4] * k + (v >> 32);
    let r4 = v & P2_M32;
    v = p2f[a * 8 + 5] * k + (v >> 32);
    let r5 = v & P2_M32;
    v = p2f[a * 8 + 6] * k + (v >> 32);
    let r6 = v & P2_M32;
    v = p2f[a * 8 + 7] * k + (v >> 32);
    let r7 = v & P2_M32;
    let cy = v >> 32;
    let t = cy;
    while t != 0 fuel 4 {
        v = wadd(r0, t);
        r0 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r1, cy);
        r1 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r2, cy);
        r2 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wsub(wadd(r3, cy), t);
        r3 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r4, cy);
        r4 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(r5, cy);
        r5 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wsub(wadd(r6, cy), t);
        r6 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        v = wadd(wadd(r7, cy), t);
        r7 = v & P2_M32;
        cy = wsub(v >> 32, (v >> 63) << 32);
        t = cy;
    }
    let w = 0;
    v = wsub(wsub(r0, 4294967295), w);
    let e0 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r1, 4294967295), w);
    let e1 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r2, 4294967295), w);
    let e2 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r3, 0), w);
    let e3 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r4, 0), w);
    let e4 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r5, 0), w);
    let e5 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r6, 1), w);
    let e6 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(r7, 4294967295), w);
    let e7 = v & P2_M32;
    w = v >> 63;
    if w == 0 {
        p2f[d * 8 + 0] = e0;
        p2f[d * 8 + 1] = e1;
        p2f[d * 8 + 2] = e2;
        p2f[d * 8 + 3] = e3;
        p2f[d * 8 + 4] = e4;
        p2f[d * 8 + 5] = e5;
        p2f[d * 8 + 6] = e6;
        p2f[d * 8 + 7] = e7;
        return 0;
    }
    p2f[d * 8 + 0] = r0;
    p2f[d * 8 + 1] = r1;
    p2f[d * 8 + 2] = r2;
    p2f[d * 8 + 3] = r3;
    p2f[d * 8 + 4] = r4;
    p2f[d * 8 + 5] = r5;
    p2f[d * 8 + 6] = r6;
    p2f[d * 8 + 7] = r7;
    return 0;
}

// d = a * b * 2^-256 mod n (a, b < n): CIOS Montgomery unrolled; each
// step is x * y + t + c with 32-bit x, y, t, c, at most 2^64 - 1.
fn p2_nmul(d: u64, a: u64, b: u64) -> u64 {
    let a0 = p2f[a * 8 + 0];
    let a1 = p2f[a * 8 + 1];
    let a2 = p2f[a * 8 + 2];
    let a3 = p2f[a * 8 + 3];
    let a4 = p2f[a * 8 + 4];
    let a5 = p2f[a * 8 + 5];
    let a6 = p2f[a * 8 + 6];
    let a7 = p2f[a * 8 + 7];
    let t0 = 0;
    let t1 = 0;
    let t2 = 0;
    let t3 = 0;
    let t4 = 0;
    let t5 = 0;
    let t6 = 0;
    let t7 = 0;
    let t8 = 0;
    let v = 0;
    let bi = 0;
    let q = 0;
    let u = 0;
    bi = p2f[b * 8 + 0];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    bi = p2f[b * 8 + 1];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    bi = p2f[b * 8 + 2];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    bi = p2f[b * 8 + 3];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    bi = p2f[b * 8 + 4];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    bi = p2f[b * 8 + 5];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    bi = p2f[b * 8 + 6];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    bi = p2f[b * 8 + 7];
    v = t0 + a0 * bi;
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
    u = v >> 32;
    q = wmul(t0, 3993025615) & P2_M32;
    v = t0 + q * 4234356049;
    v = t1 + q * 4089039554 + (v >> 32);
    t0 = v & P2_M32;
    v = t2 + q * 2803342980 + (v >> 32);
    t1 = v & P2_M32;
    v = t3 + q * 3169254061 + (v >> 32);
    t2 = v & P2_M32;
    v = t4 + q * 4294967295 + (v >> 32);
    t3 = v & P2_M32;
    v = t5 + q * 4294967295 + (v >> 32);
    t4 = v & P2_M32;
    v = t6 + q * 0 + (v >> 32);
    t5 = v & P2_M32;
    v = t7 + q * 4294967295 + (v >> 32);
    t6 = v & P2_M32;
    v = t8 + (v >> 32);
    t7 = v & P2_M32;
    t8 = u + (v >> 32);
    let w = 0;
    v = wsub(wsub(t0, 4234356049), w);
    let e0 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(t1, 4089039554), w);
    let e1 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(t2, 2803342980), w);
    let e2 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(t3, 3169254061), w);
    let e3 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(t4, 4294967295), w);
    let e4 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(t5, 4294967295), w);
    let e5 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(t6, 0), w);
    let e6 = v & P2_M32;
    w = v >> 63;
    v = wsub(wsub(t7, 4294967295), w);
    let e7 = v & P2_M32;
    w = v >> 63;
    if t8 == 1 || w == 0 {
        p2f[d * 8 + 0] = e0;
        p2f[d * 8 + 1] = e1;
        p2f[d * 8 + 2] = e2;
        p2f[d * 8 + 3] = e3;
        p2f[d * 8 + 4] = e4;
        p2f[d * 8 + 5] = e5;
        p2f[d * 8 + 6] = e6;
        p2f[d * 8 + 7] = e7;
        return 0;
    }
    p2f[d * 8 + 0] = t0;
    p2f[d * 8 + 1] = t1;
    p2f[d * 8 + 2] = t2;
    p2f[d * 8 + 3] = t3;
    p2f[d * 8 + 4] = t4;
    p2f[d * 8 + 5] = t5;
    p2f[d * 8 + 6] = t6;
    p2f[d * 8 + 7] = t7;
    return 0;
}

// Affine odd multiples (2i + 1) G for i < 64: x at slot P2_GTAB + 2i,
// y at P2_GTAB + 2i + 1 (plain, not Montgomery).
fn p2_init_gtab() -> u64 {
    p2_set(P2_GTAB + 0, 0xd898c296, 0xf4a13945, 0x2deb33a0, 0x77037d81, 0x63a440f2, 0xf8bce6e5, 0xe12c4247, 0x6b17d1f2);
    p2_set(P2_GTAB + 1, 0x37bf51f5, 0xcbb64068, 0x6b315ece, 0x2bce3357, 0x7c0f9e16, 0x8ee7eb4a, 0xfe1a7f9b, 0x4fe342e2);
    p2_set(P2_GTAB + 2, 0xc6e7fd6c, 0xfb41661b, 0xefada985, 0xe6c6b721, 0x1d4bf165, 0xc8f7ef95, 0xa6330a44, 0x5ecbe4d1);
    p2_set(P2_GTAB + 3, 0xa27d5032, 0x9a79b127, 0x384fb83d, 0xd82ab036, 0x1a64a2ec, 0x374b06ce, 0x4998ff7e, 0x8734640c);
    p2_set(P2_GTAB + 4, 0xc3d033ed, 0x21554a0d, 0x1f5be524, 0xef8c82fd, 0x08668fdf, 0xd784c856, 0x515140d2, 0x51590b7a);
    p2_set(P2_GTAB + 5, 0xfda16da4, 0xd1d0bb44, 0xd4d80888, 0x0d012f00, 0xbf8a7926, 0x8ae1bf36, 0x904a727d, 0xe0c17da8);
    p2_set(P2_GTAB + 6, 0x3187b2a3, 0x30062870, 0xa80fef5b, 0x7ef9f8b8, 0x7c01fb60, 0x25bb3066, 0xa0bf7b46, 0x8e533b6f);
    p2_set(P2_GTAB + 7, 0xc1f400b4, 0xc55e1a86, 0xcb041b21, 0x53c73633, 0xa6f59000, 0x6d069f83, 0xe0331836, 0x73eb1dbd);
    p2_set(P2_GTAB + 8, 0x90949ee0, 0xd79e8a4b, 0x2c6df8b3, 0x9e0acb8c, 0x1d71f872, 0x878938d5, 0xfedf0b71, 0xea68d7b6);
    p2_set(P2_GTAB + 9, 0x4dd048fa, 0xe85a224a, 0xa4de823f, 0x4d714fea, 0x4a8ea0c8, 0x87014a96, 0x72c9fce7, 0x2a2744c9);
    p2_set(P2_GTAB + 10, 0x74bc21d1, 0x433391d3, 0x255048bf, 0x16742ed0, 0xb0c21cda, 0x0638379d, 0x883b4c59, 0x3ed113b7);
    p2_set(P2_GTAB + 11, 0xe82a3740, 0xe2f8eefc, 0x5e9889da, 0x090d04da, 0xa4f4c68a, 0x24c843af, 0xccc4c8a2, 0x9099209a);
    p2_set(P2_GTAB + 12, 0x46072c01, 0x98e15d9d, 0x65ead58a, 0x792e284b, 0xd85ee2fc, 0x61805df2, 0xe0ac495a, 0x177c837a);
    p2_set(P2_GTAB + 13, 0xefc7bfd8, 0x9c43bbe2, 0xa1fb4df3, 0x26ee14c3, 0xb40f4e72, 0xa24091ad, 0x4ebea558, 0x63bb58cd);
    p2_set(P2_GTAB + 14, 0xe59b9d5f, 0x63668c63, 0xde3a0ef1, 0xae03af92, 0x99888265, 0xadfb3789, 0x971abae7, 0xf0454dc6);
    p2_set(P2_GTAB + 15, 0x0d034f36, 0x47e59cde, 0x75b5fa3f, 0x2a3b21ce, 0x1f9643e6, 0x4e6594e5, 0x592e2d1f, 0xb5b93ee3);
    p2_set(P2_GTAB + 16, 0x4738a73e, 0xba1abce3, 0xf0d64af8, 0x5fa68678, 0x6f75301a, 0x9c0984b6, 0xc0f1cc3a, 0x47776904);
    p2_set(P2_GTAB + 17, 0x71f1fcdc, 0x32f787ff, 0x28d5733f, 0x81b28044, 0x77648e83, 0x62318565, 0xb5b95728, 0xaa005ee6);
    p2_set(P2_GTAB + 18, 0xab03ed83, 0xc1fc7b74, 0x57884895, 0x782c4522, 0x7108c507, 0xce39b7c1, 0x102c0c25, 0xcb6d2861);
    p2_set(P2_GTAB + 19, 0x2bcecdaa, 0xe3915075, 0x30fa3e03, 0xa496716e, 0x0d6d6ce4, 0x5c35e710, 0x24d9ef51, 0x58d7614b);
    p2_set(P2_GTAB + 20, 0x67399e83, 0xfd76364e, 0xf42b1523, 0x3a582139, 0xb473bca5, 0x2e4ac86e, 0x86637c7b, 0x3250fcf6);
    p2_set(P2_GTAB + 21, 0x71d48c09, 0x15de24a0, 0x3b566a82, 0x897cd3c3, 0x1d7eb88c, 0x97b3090d, 0x667d3593, 0x42e7c342);
    p2_set(P2_GTAB + 22, 0x45ca7896, 0x672e5730, 0xdf64a4fe, 0x3c0bc0a5, 0xd4583fa6, 0xd28a3e39, 0x9c2640d7, 0x0e91c723);
    p2_set(P2_GTAB + 23, 0x3140ad55, 0x13804654, 0x75e7a5ae, 0x7e688335, 0xb8e0bd6d, 0x1a22733b, 0x550dba22, 0x5df65c3b);
    p2_set(P2_GTAB + 24, 0xf200d687, 0x84a4dc45, 0xb76f1b24, 0x41652fc5, 0x8c07fa84, 0x85f4f52d, 0x4b0c0bb6, 0x3a67e255);
    p2_set(P2_GTAB + 25, 0x02f79324, 0xa9ed16b3, 0x35a7618a, 0x8c188af7, 0x163afb0d, 0x26daf267, 0x2f1fcf43, 0x27d0f187);
    p2_set(P2_GTAB + 26, 0x3b0883d1, 0xf2e20117, 0x683e54ab, 0x576355bd, 0x4611f378, 0xdeba2fac, 0x19d80d51, 0x184ffa58);
    p2_set(P2_GTAB + 27, 0x60906e6f, 0x20d242c2, 0x63f04916, 0x45bdeccc, 0x26cb9995, 0xa4c6d908, 0x6688f359, 0xc0a66e27);
    p2_set(P2_GTAB + 28, 0x1c784def, 0xdedd693d, 0x88b58a41, 0xfd8cd1c6, 0x90853b8c, 0xa7c36da0, 0xfa195b07, 0xd6d33ade);
    p2_set(P2_GTAB + 29, 0x93d1bca6, 0x550c1245, 0x4b95eded, 0x09a166ab, 0x558a5dcb, 0x3f78245f, 0xee195d7e, 0x84aaba16);
    p2_set(P2_GTAB + 30, 0xa1b45b8b, 0x3e3f9aa0, 0x52a95b3e, 0xfac9db7d, 0xa7ae9aa0, 0xa85da026, 0x2dc7e05d, 0x301d9e50);
    p2_set(P2_GTAB + 31, 0xa17ee267, 0xd58db6ae, 0x6887ca61, 0x298d9ae4, 0x6b017d72, 0xe0d23c02, 0xb3061223, 0x6551b6f6);
    p2_set(P2_GTAB + 32, 0xcb2cd793, 0x65c100f3, 0x3aa872fd, 0xa03b0a53, 0x89d9d34e, 0xfa9aa25b, 0xfcd81356, 0x9807d699);
    p2_set(P2_GTAB + 33, 0x79634af4, 0x2f6bf924, 0x6c587853, 0xffe630b9, 0x1d091b2f, 0x86a01a4d, 0xcab11bf2, 0xc2a59cdc);
    p2_set(P2_GTAB + 34, 0x33bb291a, 0xa12d3890, 0x92af9700, 0x94e8e1fe, 0x326c48ca, 0x8ffa3ad7, 0x9ed27d16, 0xd58d4a58);
    p2_set(P2_GTAB + 35, 0xf586b9d5, 0xa5b0c9c6, 0x3b034979, 0x67271c16, 0x2dc7fef6, 0x76ea9263, 0x02726b85, 0xd45514d1);
    p2_set(P2_GTAB + 36, 0x502b3348, 0x73a92894, 0x246bfd44, 0xe0d21379, 0x11a826aa, 0xd6b09786, 0x6ddb817d, 0x419a6a64);
    p2_set(P2_GTAB + 37, 0xb09214b2, 0xdb1d6c81, 0xf3dee1e2, 0x13c6d072, 0x954c2fd5, 0x545c9fb1, 0x1102f584, 0x332544cf);
    p2_set(P2_GTAB + 38, 0xfb2776c4, 0xa0c199dd, 0xd2d138d4, 0x547b942d, 0xa179046e, 0x42014976, 0xc3996d4d, 0x22a682f7);
    p2_set(P2_GTAB + 39, 0xcbaa285d, 0x5347f649, 0x0265b068, 0x979dcc31, 0x5a54356c, 0xb918c983, 0x102223ee, 0x4f4606b0);
    p2_set(P2_GTAB + 40, 0x995d2fa2, 0x3a7de694, 0xd4175a59, 0x6067c5c3, 0xe6cfe8aa, 0x1cf258d2, 0x40dee065, 0x67a6bec2);
    p2_set(P2_GTAB + 41, 0x441feed5, 0x49c24ce1, 0x209aca6c, 0x1542c7ee, 0x464d4499, 0x6c249b49, 0x22d13158, 0xde692b70);
    p2_set(P2_GTAB + 42, 0x9b82d28d, 0x7544dc12, 0xd009b30f, 0x8f4bc4c6, 0x1d8f4b49, 0xd0423086, 0x6f1ff104, 0x986ae250);
    p2_set(P2_GTAB + 43, 0x1bb07e97, 0x25110c44, 0x9c189f25, 0xd86fc628, 0x7d3c7b61, 0xe328a4d9, 0xa6460e0a, 0x003cccc0);
    p2_set(P2_GTAB + 44, 0xfae0ba03, 0x79c78080, 0xdd29d6d9, 0x0f5f609e, 0xdff0672e, 0x3ecd0f5d, 0x70bde99b, 0xa891d066);
    p2_set(P2_GTAB + 45, 0x166934ae, 0xefc3edc8, 0xfeb0f2cc, 0x1c6b38f0, 0x033c1ce7, 0x419a88c4, 0x2cbfa1c1, 0xb596cd92);
    p2_set(P2_GTAB + 46, 0x7b1c0d7c, 0x51d68922, 0x3e19066d, 0xdd5b3158, 0x83071bbc, 0x595361ea, 0x48958708, 0x42c315cc);
    p2_set(P2_GTAB + 47, 0xb2f9b1b9, 0xd6c4a72b, 0xeb87f164, 0x74f1a1e1, 0xbb7a7990, 0x2914d1df, 0x571b9585, 0x649a61ce);
    p2_set(P2_GTAB + 48, 0xa5674455, 0x7d228ce6, 0x758fd4fd, 0x28fb7ea9, 0x866e6c05, 0xbb22b146, 0x98068875, 0xf785b0e0);
    p2_set(P2_GTAB + 49, 0x10d62408, 0xe7bc490c, 0x5f3aa60a, 0x4b04b6fd, 0x0d9f5b41, 0xe15c767f, 0x6080da6e, 0x73fdb0bf);
    p2_set(P2_GTAB + 50, 0x018e22b1, 0x044360f0, 0xe81008ff, 0x95f7eb56, 0x3c1d68bc, 0xaadee686, 0x4d9de43e, 0x672c4a51);
    p2_set(P2_GTAB + 51, 0x91f37104, 0x99353991, 0x9704d941, 0x13624658, 0xace203f7, 0x611de5a4, 0x96a25bfe, 0x548c7e91);
    p2_set(P2_GTAB + 52, 0x7449d036, 0xf126ec9f, 0x8de9b983, 0x982b1ca7, 0x54b88039, 0x5a478022, 0xc9d95245, 0x6f01bd49);
    p2_set(P2_GTAB + 53, 0x989e17db, 0x360233dd, 0xc3749b08, 0xa78551bf, 0x608776ce, 0x11a0f21a, 0xf1d5deab, 0x1562080f);
    p2_set(P2_GTAB + 54, 0xdf6e60a0, 0xdec1dff7, 0x62c1eada, 0xc2a595b7, 0xfe7fea2c, 0x7571a109, 0xa068c926, 0x079dba7b);
    p2_set(P2_GTAB + 55, 0xb4824dea, 0xfb0da5ae, 0x5751a397, 0x83eb2df3, 0x2a9588ab, 0x1d223f9d, 0x43d4d181, 0xdc1e19b7);
    p2_set(P2_GTAB + 56, 0xd0f56077, 0x8abd97b1, 0x2d6c6bd8, 0x289d406e, 0xea907f86, 0x126d45a8, 0xbb4d2865, 0xc116e30e);
    p2_set(P2_GTAB + 57, 0xa410c206, 0x313fd7fd, 0x9e59c8c5, 0x7d5bd5e8, 0xb13b8765, 0xb8b16d9b, 0xc35b30c2, 0xe9478823);
    p2_set(P2_GTAB + 58, 0x0faa4b45, 0xa2b6ea0e, 0x9e8dc8ec, 0xe5094111, 0xfca9bdf7, 0x765b2784, 0xfe0c6437, 0x665f1a6f);
    p2_set(P2_GTAB + 59, 0x2b7f4ccf, 0x6e25a660, 0x81e215bc, 0x7dede5bf, 0xf7eac37f, 0x6e8cca29, 0x9ffd18c2, 0x490e2ca4);
    p2_set(P2_GTAB + 60, 0x0d32af0e, 0x5939ac38, 0x8b724fd5, 0x3e7910a0, 0x8d990001, 0x2d3a6b3d, 0xedd3da9a, 0x059ccb19);
    p2_set(P2_GTAB + 61, 0x97fe91d1, 0x928e1e3c, 0x3956cecd, 0x1621f7a3, 0x9345638e, 0xda65281b, 0xcad49159, 0xbb6ad7ec);
    p2_set(P2_GTAB + 62, 0x5d8bdac1, 0x32a29082, 0x01a7cd38, 0xdf53c8af, 0x8acc7d8f, 0x2a1f28a0, 0x5bf5dc80, 0x6a9501d8);
    p2_set(P2_GTAB + 63, 0x5f1ef1a3, 0x30aff53d, 0x697a6f35, 0xf8461b5c, 0x4a3c56a3, 0x81c6c6e4, 0x93473743, 0xca640ad1);
    p2_set(P2_GTAB + 64, 0x54ea3410, 0x11aa2ec2, 0xcbf39f66, 0x9c7046af, 0x537dd5e0, 0x343d0535, 0x458d8e5b, 0x34325dcb);
    p2_set(P2_GTAB + 65, 0xf3c869c9, 0x6f3b1601, 0xad76feb8, 0x794deb3e, 0x49676718, 0x96cd238c, 0x50295547, 0x8568d1dc);
    p2_set(P2_GTAB + 66, 0x10a6483c, 0xd916cd0b, 0xce596ff8, 0xa46a6529, 0x52466883, 0xeaef897b, 0xb622fa8c, 0x2d27033c);
    p2_set(P2_GTAB + 67, 0xedc331b2, 0x599a4bf4, 0xab147bf9, 0x2a05d594, 0x09832688, 0xd0123f6d, 0x148e92a4, 0xea177493);
    p2_set(P2_GTAB + 68, 0x5c1874fe, 0x1db82b9f, 0x6b7459b2, 0x1bab3323, 0x99cb5585, 0xe90d03a2, 0x1565810b, 0x52910a01);
    p2_set(P2_GTAB + 69, 0xca42a562, 0xdd2b2504, 0x4c597233, 0x05490ffc, 0x65bcdfd1, 0x511c2b18, 0xf660528d, 0xe3d03339);
    p2_set(P2_GTAB + 70, 0x9260e969, 0x8b49bb9d, 0xbff2a1da, 0x9fae27b0, 0xf601dc0a, 0xaa5d897c, 0x4af29f6a, 0x6e4b2057);
    p2_set(P2_GTAB + 71, 0xafa16213, 0xc0ac3c58, 0xefd04659, 0x3e937c54, 0x0896b1d2, 0x46d7eaad, 0xa86c4f26, 0x61d496ee);
    p2_set(P2_GTAB + 72, 0xcc4940cd, 0x36920e63, 0xef294a13, 0xd62b953b, 0xbb46a198, 0x4457d51d, 0x3e610624, 0x392c4bba);
    p2_set(P2_GTAB + 73, 0x87146bd2, 0x5fded582, 0x56882209, 0xfcfd8679, 0x6b594c91, 0xb3c3d7bf, 0xd6af849d, 0xe50c821a);
    p2_set(P2_GTAB + 74, 0xe021934b, 0x6cd5ed29, 0x71bbd4fc, 0x61a043cd, 0xd4432405, 0x3e1cd4ee, 0xdd81431f, 0x8d435a0f);
    p2_set(P2_GTAB + 75, 0xeaa1d1ac, 0x968f1cec, 0x75feeb9b, 0x08f9ce94, 0x2a671076, 0x532912cb, 0x81b32c85, 0xbcd84336);
    p2_set(P2_GTAB + 76, 0x0893be7b, 0x17d87134, 0xb38029c0, 0xf4efe021, 0x72d5c720, 0x1a9d18eb, 0xdba27725, 0x5821b002);
    p2_set(P2_GTAB + 77, 0xe59f2363, 0x1bbe9540, 0x25ded1c3, 0x869c04f1, 0x3fff5866, 0xdf9b62f6, 0x7a538534, 0x23ec12d6);
    p2_set(P2_GTAB + 78, 0xf0222957, 0xd4dbc74d, 0xdcb58b8b, 0x624289e1, 0xd3aea625, 0x121ef296, 0x4beebf77, 0xdbd2f3d3);
    p2_set(P2_GTAB + 79, 0x3838fb9f, 0x3e344b3b, 0x3edb809e, 0x587e5213, 0xbc26ed34, 0xeb3e890a, 0x7e5762d0, 0x94a16bbe);
    p2_set(P2_GTAB + 80, 0xa8a3b072, 0x2cdcf0c2, 0x700bb9b1, 0x1e2a1b96, 0x3dc72e91, 0x8464c309, 0x2eed358c, 0xd829ab2d);
    p2_set(P2_GTAB + 81, 0xb543775e, 0xcf3bc0b0, 0xd406aaf7, 0x166273e2, 0x2a598059, 0xe1f6c7be, 0x59cae899, 0x3ec1bbe4);
    p2_set(P2_GTAB + 82, 0x67e045e8, 0x28b945c8, 0xfe1aa0bd, 0x631e6edd, 0x85630a57, 0x61e3fe02, 0x82fdda57, 0x8ff01da6);
    p2_set(P2_GTAB + 83, 0x1b7d52d8, 0x5e039b1b, 0x7b0f557f, 0x72565cec, 0xe58038b4, 0x645291e2, 0xf709bc92, 0x3be3b91e);
    p2_set(P2_GTAB + 84, 0xc9f64e8b, 0x1f97fea1, 0x5dab9175, 0xa942f1f9, 0x65bdd242, 0x3fbea9cf, 0x1caffc0e, 0x84d06719);
    p2_set(P2_GTAB + 85, 0xb30900d9, 0xc46fbcd4, 0x351ef683, 0x61304a7c, 0xcaf3f8b3, 0xc68bfd91, 0xf5b6ea38, 0xd8c9d818);
    p2_set(P2_GTAB + 86, 0x889334fc, 0x672fc426, 0x9d296f1c, 0x9433543b, 0xaee48687, 0xf49d996f, 0x3cbff9c5, 0xd2b3ef86);
    p2_set(P2_GTAB + 87, 0x8e2f4f0e, 0xd4511c8e, 0xf1b1baeb, 0x921ba797, 0x035cf83c, 0x5b046629, 0x1025a8ee, 0x566d7e00);
    p2_set(P2_GTAB + 88, 0x1f461042, 0xc96a4975, 0x141f580f, 0x21b5fa95, 0xe31a34fa, 0x3e70b728, 0xfd84b49a, 0xfc8b9e62);
    p2_set(P2_GTAB + 89, 0x4f3d820d, 0xf51db652, 0x5a014ab0, 0x6da77b7c, 0x0b63b608, 0x8bfc86cb, 0x2a5816f7, 0xd5b4287a);
    p2_set(P2_GTAB + 90, 0x387738ca, 0x89c4cc1d, 0xbc707101, 0xf240907e, 0x6dd3f71e, 0x30c61943, 0xc7de6ba1, 0x07a1e7e2);
    p2_set(P2_GTAB + 91, 0x4d3c7049, 0x41a8d771, 0x58e45dd2, 0x03123fe1, 0xcb47806d, 0xb2828204, 0xaa3fd5ff, 0x9cfc4945);
    p2_set(P2_GTAB + 92, 0xb90a4a9d, 0x291d9c0a, 0x3679e294, 0xe55acd83, 0xdc29a3c6, 0x414994e1, 0x0614a355, 0xd73fc630);
    p2_set(P2_GTAB + 93, 0x78e83eb1, 0x31dd9411, 0x00c88792, 0xc0d43d80, 0xce01e631, 0xb1b71c30, 0x2cd69c0d, 0x03ed6f0e);
    p2_set(P2_GTAB + 94, 0x7d462774, 0x8aa17c95, 0xdd4388c8, 0xedf5380b, 0xa1a2b0c0, 0x29f9e1eb, 0x9b4d0d13, 0xdabd6202);
    p2_set(P2_GTAB + 95, 0xa77ea93f, 0xed0cc412, 0xd577e42e, 0xcc263496, 0x65424681, 0x31cb9889, 0xc8ad3fcd, 0x9ac784cd);
    p2_set(P2_GTAB + 96, 0x34bf9a19, 0xbf1949e6, 0xd17fe6d3, 0xb067b13c, 0x6b9faa62, 0xb6bd8a41, 0x714547d0, 0x20668209);
    p2_set(P2_GTAB + 97, 0xa9d1fd83, 0x076a4965, 0xaa682fbd, 0xa1fd67f8, 0x930de06d, 0xde5738a8, 0x0168fe5d, 0x113ca8c8);
    p2_set(P2_GTAB + 98, 0x4c8c609c, 0x8a0e8317, 0x11e3a74c, 0x49688dc9, 0x7e1dbcc7, 0x1ad0857e, 0xb4afe0f0, 0x21508b35);
    p2_set(P2_GTAB + 99, 0x40f7fcb5, 0x9408df41, 0x446fe12d, 0x8ccd53fc, 0x4ad64ae9, 0x83681e41, 0xf58be2cd, 0xe2f8f5d3);
    p2_set(P2_GTAB + 100, 0x749833af, 0x76ae0b0e, 0xfbe717c2, 0xb17ad259, 0xc7269ad1, 0x85b3bf94, 0x9e4a1407, 0xcfc74658);
    p2_set(P2_GTAB + 101, 0x30978ef8, 0x11e7bb19, 0xef0e41f6, 0xe8a1006a, 0xe271322c, 0xbe4f9367, 0x0b5be979, 0x9ee25d02);
    p2_set(P2_GTAB + 102, 0xfc2aabf6, 0x7f3fb1c1, 0x31d5ed29, 0xf3799871, 0x4f7232d6, 0x6033c611, 0x112b3f5d, 0x99f888ff);
    p2_set(P2_GTAB + 103, 0xdfce6f67, 0xfc983789, 0x706ac282, 0xe4bfa2b0, 0x3f8b3a2d, 0x4f3531d9, 0x80271b23, 0x5d6cb143);
    p2_set(P2_GTAB + 104, 0x62ab6cc2, 0x496bbc61, 0x9abbc3aa, 0xfff59bdc, 0x6db1fe12, 0x70a8313e, 0x52904a67, 0xd4cf299b);
    p2_set(P2_GTAB + 105, 0xe51769f9, 0xf9346544, 0xc22d751e, 0xffed4546, 0x5f292428, 0xe4d8a113, 0xa52a4c83, 0xfc494ce7);
    p2_set(P2_GTAB + 106, 0xe649ce7f, 0xd4ea99cf, 0xfc7d75bb, 0xd897e7a5, 0x28dedac2, 0xe77a915d, 0x9aac1fc3, 0xf9c1c90b);
    p2_set(P2_GTAB + 107, 0xfa54a06b, 0xab113c2d, 0x5d38d3dc, 0x144bec23, 0xef2f1a7f, 0x42429ee2, 0xa844cd38, 0x7c7deb67);
    p2_set(P2_GTAB + 108, 0x39585f43, 0x04321912, 0xb9a17624, 0x5700d21e, 0x9019993b, 0x72399f89, 0x07257fa1, 0x05949c04);
    p2_set(P2_GTAB + 109, 0xf7233606, 0x07401e7b, 0xdc71f1d9, 0x9bf0d4e8, 0x12db1759, 0x45dff173, 0x1dc39756, 0xbdf1d7ea);
    p2_set(P2_GTAB + 110, 0xb85b089e, 0xcad2cccd, 0xe8063cb1, 0x6233002b, 0x1093724f, 0x0fe2c0ae, 0x7a1f679b, 0x3fc42406);
    p2_set(P2_GTAB + 111, 0xc6629ecf, 0x66aaaef8, 0xf7934c94, 0xcf9fc800, 0xeda98d26, 0x2aedbb47, 0x9e581be5, 0x5bb24300);
    p2_set(P2_GTAB + 112, 0x04d85e13, 0xa73c1a30, 0xf5b4bfe1, 0x8e4100d7, 0x88c13fd7, 0x467d26bf, 0x96a9454d, 0x95e3476b);
    p2_set(P2_GTAB + 113, 0x32b7bcca, 0x9bfd92a1, 0xc830228e, 0x4043f9d4, 0xf340e0ec, 0xa88dcbf9, 0xa10f7550, 0x4676645e);
    p2_set(P2_GTAB + 114, 0x406b50e4, 0xf4bc4671, 0x2209b18d, 0x03cbb8d5, 0xecb67bba, 0x8f6e6637, 0xa3978fe3, 0x49efa5f0);
    p2_set(P2_GTAB + 115, 0x6deef872, 0xb7210c6a, 0xcb555371, 0x0bd2e06a, 0xac153b35, 0x9148ff2b, 0x05e93452, 0x8551c536);
    p2_set(P2_GTAB + 116, 0x3de16f2d, 0xa697ef31, 0xb2b91283, 0x72850383, 0x0497c5b0, 0x45bd7720, 0x0c3d1048, 0xf9d9f00c);
    p2_set(P2_GTAB + 117, 0xa4c34e09, 0x85f8e9d1, 0xb92b6cba, 0x4d99ef6d, 0x537b8fcd, 0x473f886a, 0x04154e79, 0x0ddee1f4);
    p2_set(P2_GTAB + 118, 0x4d5a20c5, 0xd19c9b1d, 0x2ba4b223, 0x41af2eae, 0x266fa0af, 0x59f33217, 0xf0204768, 0x050f1973);
    p2_set(P2_GTAB + 119, 0x92e16df0, 0xb02b3a10, 0xb6b540ae, 0x13d0e0a9, 0xa272feaf, 0xd1fea9a5, 0x8d64df2a, 0xe3a723ef);
    p2_set(P2_GTAB + 120, 0x00cb7a69, 0xada7e963, 0xb26cd86e, 0xbec04e4d, 0x8af6741b, 0xd9aa4cfc, 0xff0e7073, 0xe78e6b2a);
    p2_set(P2_GTAB + 121, 0x311638c8, 0x3b68ea73, 0xb0496b7d, 0xc3042b42, 0xaddaeea8, 0x9e36a299, 0xe6c87bde, 0x14442eb0);
    p2_set(P2_GTAB + 122, 0xe99aac39, 0x7c2b237b, 0xb0024f02, 0x19e7c3f9, 0x97fec477, 0xdd847472, 0xd2a547d0, 0x811a6c2b);
    p2_set(P2_GTAB + 123, 0xd083ff64, 0xa12aa0c4, 0x18368f72, 0x058cec6f, 0xea4bfed6, 0x1524a0f5, 0xd163d0cb, 0xa9230acb);
    p2_set(P2_GTAB + 124, 0x32248956, 0xec9b2d37, 0xec05db6d, 0xe827db6e, 0x7c1538c6, 0xd83b1b49, 0x4ed385de, 0x8ac7e1b9);
    p2_set(P2_GTAB + 125, 0xadb1e63c, 0x01754c4a, 0xc89743d8, 0x6444f1bf, 0xe2448a48, 0x7067cfd8, 0x3913ccb5, 0x2bc15c27);
    p2_set(P2_GTAB + 126, 0xc42d623c, 0x67cebdfa, 0xc6aaad35, 0xa8d4eb58, 0x65f16013, 0xd2a5d0a7, 0x6baca8e2, 0x534d45db);
    p2_set(P2_GTAB + 127, 0x419e500c, 0x17fdf664, 0xf23a631d, 0xeef093e0, 0x992ccec8, 0x4154357f, 0x9a2a54e4, 0xfad669c8);
    return 0;
}
// END GENERATED

// d = a^-1 mod n for a in Montgomery form mod n: a^(n-2) with a 4-bit fixed
// window; the digits of the public exponent index the table directly.
fn p2_sinv(d: u64, a: u64) -> u64 {
    p2_copy(P2_ITAB, P2_ONEN);
    let j = 1;
    while j < 16 fuel 15 {
        p2_nmul(P2_ITAB + j, P2_ITAB + j - 1, a);
        j = j + 1;
    }
    let acc = P2_T3;
    p2_copy(acc, P2_ITAB + 15);
    let i = 1;
    while i < 64 fuel 63 {
        let k = 63 - i;
        let digit = (p2f[P2_NM2 * 8 + (k >> 3)] >> (4 * (k & 7))) & 15;
        p2_nmul(acc, acc, acc);
        p2_nmul(acc, acc, acc);
        p2_nmul(acc, acc, acc);
        p2_nmul(acc, acc, acc);
        if digit != 0 {
            p2_nmul(acc, acc, P2_ITAB + digit);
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
    p2_fmul(t, t, u);
    p2_fmulk(alpha, t, 3);
    // Z3 = (Y + Z)^2 - gamma - delta
    p2_fadd(t, p + 1, p + 2);
    p2_fsqr(t, t);
    p2_fsub(t, t, gamma);
    p2_fsub(q + 2, t, delta);
    // X3 = alpha^2 - 8 beta
    p2_fmulk(beta, beta, 4);
    p2_fsqr(t, alpha);
    p2_fsub(t, t, beta);
    p2_fsub(q, t, beta);
    // Y3 = alpha (4 beta - X3) - 8 gamma^2
    p2_fsub(u, beta, q);
    p2_fmul(u, u, alpha);
    p2_fsqr(gamma, gamma);
    p2_fmulk(gamma, gamma, 8);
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

// Bits [bit, bit + now) of slot a (now <= 8); zeros past bit 255.
fn p2_bits(a: u64, bit: u64, now: u64) -> u64 {
    let li = bit >> 5;
    let lo = p2f[a * 8 + li];
    let hi = 0;
    if li < 7 {
        hi = p2f[a * 8 + li + 1];
    }
    return ((lo | (hi << 32)) >> (bit & 31)) & ((1 << now) - 1);
}

// wNAF of the 256-bit slot a with window w into p2_naf[264 * which ..]:
// 0, or 2 * |digit| + (1 if digit < 0) at bit i (i <= 256).
fn p2_wnaf(which: u64, a: u64, w: u64) -> u64 {
    let base = 264 * which;
    let i = 0;
    while i < 264 fuel 264 {
        p2_naf[base + i] = 0;
        i = i + 1;
    }
    let carry = 0;
    let bit = 0;
    while bit < 256 fuel 512 {
        if p2_bits(a, bit, 1) == carry {
            bit = bit + 1;
            continue;
        }
        let now = w;
        if now > 256 - bit {
            now = 256 - bit;
        }
        let word = p2_bits(a, bit, now) + carry;
        carry = (word >> (w - 1)) & 1;
        let code = word * 2;
        if carry == 1 {
            code = ((1 << w) - word) * 2 + 1;
        }
        p2_naf[base + bit] = code;
        bit = bit + now;
    }
    if carry == 1 {
        p2_naf[base + 256] = 2;
    }
    return 0;
}

// P2_ACC += (neg ? -1 : 1) * the point (x, y, z); z is P2_ONEP for an
// affine table entry.
fn p2_add_signed(x: u64, y: u64, z: u64, neg: u64) -> u64 {
    p2_copy(P2_NEG, x);
    if neg == 1 {
        p2_fsub(P2_NEG + 1, P2_ZERO, y);
    } else {
        p2_copy(P2_NEG + 1, y);
    }
    p2_copy(P2_NEG + 2, z);
    p2_pt_add(P2_ACC, P2_ACC, P2_NEG);
    return 0;
}

// P2_ACC = u1 * G + u2 * Q (u1, u2 plain scalars < n; Q affine at P2_QTAB).
fn p2_shamir(u1: u64, u2: u64) -> u64 {
    p2_pt_dbl(P2_QD, P2_QTAB);
    let j = 1;
    while j < 8 fuel 7 {
        p2_pt_add(P2_QTAB + 3 * j, P2_QTAB + 3 * j - 3, P2_QD);
        j = j + 1;
    }
    p2_wnaf(0, u1, 8);
    p2_wnaf(1, u2, 5);
    let top = 0;
    let k = 0;
    while k <= 256 fuel 257 {
        if (p2_naf[k] | p2_naf[264 + k]) != 0 {
            top = k;
        }
        k = k + 1;
    }
    p2_pt_inf(P2_ACC);
    let i = 0;
    while i <= top fuel 257 {
        k = top - i;
        if p2_iszero(P2_ACC + 2) == 0 {
            p2_pt_dbl(P2_ACC, P2_ACC);
        }
        let c = p2_naf[k];
        if c != 0 {
            let e = P2_GTAB + 2 * (c >> 2);
            p2_add_signed(e, e + 1, P2_ONEP, c & 1);
        }
        c = p2_naf[264 + k];
        if c != 0 {
            let f = P2_QTAB + 3 * (c >> 2);
            p2_add_signed(f, f + 1, f + 2, c & 1);
        }
        i = i + 1;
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

// ECDSA verification on slots P2_E (digest), P2_R, P2_S, P2_X, P2_Y; with
// lows = 1 Tempo's rule s <= n/2 applies first. 0 valid, 2 invalid.
fn p2_verify_slots(lows: u64) -> u64 {
    p2_nver = p2_nver + 1;
    // Tempo: s > n/2 is rejected before the backend runs.
    if lows == 1 && p2_lt(P2_NH, P2_S) == 1 {
        return 2;
    }
    if p2_iszero(P2_S) == 1 || p2_lt(P2_S, P2_N) == 0 {
        return 2;
    }
    if p2_iszero(P2_R) == 1 || p2_lt(P2_R, P2_N) == 0 {
        return 2;
    }
    // Public key: uncompressed point with coordinates < p on the curve.
    if p2_lt(P2_X, P2_P) == 0 || p2_lt(P2_Y, P2_P) == 0 {
        return 2;
    }
    p2_copy(P2_XM, P2_X);
    p2_copy(P2_YM, P2_Y);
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
    p2_nmul(P2_W, P2_S, P2_RRN);
    p2_sinv(P2_W, P2_W);
    p2_nmul(P2_U1, P2_E, P2_W);
    p2_nmul(P2_U2, P2_R, P2_W);
    let q = P2_QTAB;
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
    p2_fmul(P2_T2, P2_R, P2_T1);
    if p2_eq(P2_T2, P2_ACC) == 1 {
        return 0;
    }
    if p2_lt(P2_R, P2_PMN) == 1 {
        p2_add(P2_T3, P2_R, P2_N, P2_P);
        p2_fmul(P2_T2, P2_T3, P2_T1);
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
    return p2_verify_slots(1);
}

// EIP-7951 P256VERIFY on n bytes at in_addr: 32 (and the word 1 at out_addr)
// when valid, else 0 with nothing written.
fn p256_verify_precompile(in_addr: u64, n: u64, out_addr: u64) -> u64 {
    if n != 160 {
        return 0;
    }
    p2_init();
    p2_load(P2_E, in_addr);
    p2_load(P2_R, in_addr + 32);
    p2_load(P2_S, in_addr + 64);
    p2_load(P2_X, in_addr + 96);
    p2_load(P2_Y, in_addr + 128);
    if p2_verify_slots(0) != 0 {
        return 0;
    }
    let i = 0;
    while i < 31 fuel 31 {
        store8(out_addr + i, 0);
        i = i + 1;
    }
    store8(out_addr + 31, 1);
    return 32;
}

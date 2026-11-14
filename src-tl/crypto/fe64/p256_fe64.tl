// Straight-line limb code (once generated, now maintained as source).
// P-256 base field p = 2^256 - 2^224 + 2^192 + 2^96 - 1 on four 64-bit
// limbs, constant time, for the register-allocating tl0 compiler (selfhost4:
// mulhi, adc, sbb, carry, not). An element is a slot of p64_v (limb i at
// p64_v[s * 4 + i], least significant first), fully reduced. mul / sqr are
// Montgomery products a b 2^-256 mod p (p = -1 mod 2^64, so the reduction
// digit of each round is the low word); add / sub / reduce work in either
// form. tomont / frommont convert; p64_from32 / p64_to32 move plain values
// from / to p256.tl's 8 x 32-bit p2f slots (link after p256.tl).
// Kept in src-tl/crypto/fe64/ (outside clash.sh's crypto/*.tl glob) until the
// default compiler has the intrinsics. Every ct_ function passes ctlint.
const P64_P0 = 18446744073709551615;
const P64_P1 = 4294967295;
const P64_P3 = 18446744069414584321;
const P64_NSLOT = 64;
// Slot 0 holds R^2 mod p, slot 1 holds 1 (after p64_init).
const P64_R2 = 0;
const P64_ONE = 1;
var p64_v: [u64; 256];

const P64_R2_0 = 3;
const P64_R2_1 = 18446744056529682431;
const P64_R2_2 = 18446744073709551614;
const P64_R2_3 = 21474836477;
const P64_RINV32_0 = 0;
const P64_RINV32_1 = 3;
const P64_RINV32_2 = 4294967294;
const P64_RINV32_3 = 1;
const P64_RINV32_4 = 2;
const P64_RINV32_5 = 4294967293;
const P64_RINV32_6 = 3;
const P64_RINV32_7 = 4294967294;

// d = a * b * 2^-256 mod p (a, b < p; d may alias a or b).
// ct-public: d a b
fn ct_p64_mul(d: u64, a: u64, b: u64) -> u64 {
    let a0 = p64_v[a * 4 + 0];
    let a1 = p64_v[a * 4 + 1];
    let a2 = p64_v[a * 4 + 2];
    let a3 = p64_v[a * 4 + 3];
    let b0 = p64_v[b * 4 + 0];
    let b1 = p64_v[b * 4 + 1];
    let b2 = p64_v[b * 4 + 2];
    let b3 = p64_v[b * 4 + 3];
    let c0 = 0;
    let c1 = 0;
    let c2 = 0;
    let lo = wmul(a0, b0);
    let hi = mulhi(a0, b0);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r0 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a0, b1);
    hi = mulhi(a0, b1);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a1, b0);
    hi = mulhi(a1, b0);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r1 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a0, b2);
    hi = mulhi(a0, b2);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a1, b1);
    hi = mulhi(a1, b1);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a2, b0);
    hi = mulhi(a2, b0);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r2 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a0, b3);
    hi = mulhi(a0, b3);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a1, b2);
    hi = mulhi(a1, b2);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a2, b1);
    hi = mulhi(a2, b1);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a3, b0);
    hi = mulhi(a3, b0);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r3 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a1, b3);
    hi = mulhi(a1, b3);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a2, b2);
    hi = mulhi(a2, b2);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a3, b1);
    hi = mulhi(a3, b1);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r4 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a2, b3);
    hi = mulhi(a2, b3);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a3, b2);
    hi = mulhi(a3, b2);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r5 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a3, b3);
    hi = mulhi(a3, b3);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r6 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    let r7 = c0;
    let k = 0;
    let m = r0;
    let l1 = wmul(m, P64_P1);
    let h1 = mulhi(m, P64_P1);
    let l3 = wmul(m, P64_P3);
    let h3 = mulhi(m, P64_P3);
    let w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r1 = adc(r1, w1, 0);
    r2 = adc(r2, h1, carry());
    r3 = adc(r3, l3, carry());
    r4 = adc(r4, h3, carry());
    k = carry();
    m = r1;
    l1 = wmul(m, P64_P1);
    h1 = mulhi(m, P64_P1);
    l3 = wmul(m, P64_P3);
    h3 = mulhi(m, P64_P3);
    w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r2 = adc(r2, w1, 0);
    r3 = adc(r3, h1, carry());
    r4 = adc(r4, l3, carry());
    r5 = adc(r5, h3, carry());
    k = carry();
    m = r2;
    l1 = wmul(m, P64_P1);
    h1 = mulhi(m, P64_P1);
    l3 = wmul(m, P64_P3);
    h3 = mulhi(m, P64_P3);
    w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r3 = adc(r3, w1, 0);
    r4 = adc(r4, h1, carry());
    r5 = adc(r5, l3, carry());
    r6 = adc(r6, h3, carry());
    k = carry();
    m = r3;
    l1 = wmul(m, P64_P1);
    h1 = mulhi(m, P64_P1);
    l3 = wmul(m, P64_P3);
    h3 = mulhi(m, P64_P3);
    w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r4 = adc(r4, w1, 0);
    r5 = adc(r5, h1, carry());
    r6 = adc(r6, l3, carry());
    r7 = adc(r7, h3, carry());
    k = carry();
    let t0 = sbb(r4, P64_P0, 0);
    let t1 = sbb(r5, P64_P1, carry());
    let t2 = sbb(r6, 0, carry());
    let t3 = sbb(r7, P64_P3, carry());
    let t4 = sbb(k, 0, carry());
    m = wsub(0, carry());
    let n = not(m);
    p64_v[d * 4 + 0] = (r4 & m) | (t0 & n);
    p64_v[d * 4 + 1] = (r5 & m) | (t1 & n);
    p64_v[d * 4 + 2] = (r6 & m) | (t2 & n);
    p64_v[d * 4 + 3] = (r7 & m) | (t3 & n);
    return 0;
}

// d = a^2 * 2^-256 mod p (a < p).
// ct-public: d a
fn ct_p64_sqr(d: u64, a: u64) -> u64 {
    let a0 = p64_v[a * 4 + 0];
    let a1 = p64_v[a * 4 + 1];
    let a2 = p64_v[a * 4 + 2];
    let a3 = p64_v[a * 4 + 3];
    let c0 = 0;
    let c1 = 0;
    let c2 = 0;
    let lo = wmul(a0, a1);
    let hi = mulhi(a0, a1);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r1 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a0, a2);
    hi = mulhi(a0, a2);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r2 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a0, a3);
    hi = mulhi(a0, a3);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    lo = wmul(a1, a2);
    hi = mulhi(a1, a2);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r3 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a1, a3);
    hi = mulhi(a1, a3);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r4 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    lo = wmul(a2, a3);
    hi = mulhi(a2, a3);
    c0 = adc(c0, lo, 0);
    c1 = adc(c1, hi, carry());
    c2 = wadd(c2, carry());
    let r5 = c0;
    c0 = c1;
    c1 = c2;
    c2 = 0;
    let r6 = c0;
    let r7 = c1;
    r1 = adc(r1, r1, 0);
    r2 = adc(r2, r2, carry());
    r3 = adc(r3, r3, carry());
    r4 = adc(r4, r4, carry());
    r5 = adc(r5, r5, carry());
    r6 = adc(r6, r6, carry());
    r7 = adc(r7, r7, carry());
    lo = wmul(a0, a0);
    hi = mulhi(a0, a0);
    let r0 = lo;
    r1 = adc(r1, hi, 0);
    lo = wmul(a1, a1);
    hi = mulhi(a1, a1);
    r2 = adc(r2, lo, carry());
    r3 = adc(r3, hi, carry());
    lo = wmul(a2, a2);
    hi = mulhi(a2, a2);
    r4 = adc(r4, lo, carry());
    r5 = adc(r5, hi, carry());
    lo = wmul(a3, a3);
    hi = mulhi(a3, a3);
    r6 = adc(r6, lo, carry());
    r7 = adc(r7, hi, carry());
    let k = 0;
    let m = r0;
    let l1 = wmul(m, P64_P1);
    let h1 = mulhi(m, P64_P1);
    let l3 = wmul(m, P64_P3);
    let h3 = mulhi(m, P64_P3);
    let w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r1 = adc(r1, w1, 0);
    r2 = adc(r2, h1, carry());
    r3 = adc(r3, l3, carry());
    r4 = adc(r4, h3, carry());
    k = carry();
    m = r1;
    l1 = wmul(m, P64_P1);
    h1 = mulhi(m, P64_P1);
    l3 = wmul(m, P64_P3);
    h3 = mulhi(m, P64_P3);
    w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r2 = adc(r2, w1, 0);
    r3 = adc(r3, h1, carry());
    r4 = adc(r4, l3, carry());
    r5 = adc(r5, h3, carry());
    k = carry();
    m = r2;
    l1 = wmul(m, P64_P1);
    h1 = mulhi(m, P64_P1);
    l3 = wmul(m, P64_P3);
    h3 = mulhi(m, P64_P3);
    w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r3 = adc(r3, w1, 0);
    r4 = adc(r4, h1, carry());
    r5 = adc(r5, l3, carry());
    r6 = adc(r6, h3, carry());
    k = carry();
    m = r3;
    l1 = wmul(m, P64_P1);
    h1 = mulhi(m, P64_P1);
    l3 = wmul(m, P64_P3);
    h3 = mulhi(m, P64_P3);
    w1 = adc(m, l1, 0);
    h1 = wadd(h1, carry());
    h3 = wadd(h3, k);
    r4 = adc(r4, w1, 0);
    r5 = adc(r5, h1, carry());
    r6 = adc(r6, l3, carry());
    r7 = adc(r7, h3, carry());
    k = carry();
    let t0 = sbb(r4, P64_P0, 0);
    let t1 = sbb(r5, P64_P1, carry());
    let t2 = sbb(r6, 0, carry());
    let t3 = sbb(r7, P64_P3, carry());
    let t4 = sbb(k, 0, carry());
    m = wsub(0, carry());
    let n = not(m);
    p64_v[d * 4 + 0] = (r4 & m) | (t0 & n);
    p64_v[d * 4 + 1] = (r5 & m) | (t1 & n);
    p64_v[d * 4 + 2] = (r6 & m) | (t2 & n);
    p64_v[d * 4 + 3] = (r7 & m) | (t3 & n);
    return 0;
}

// d = a + b mod p (a, b < p).
// ct-public: d a b
fn ct_p64_add(d: u64, a: u64, b: u64) -> u64 {
    let a0 = p64_v[a * 4 + 0];
    let a1 = p64_v[a * 4 + 1];
    let a2 = p64_v[a * 4 + 2];
    let a3 = p64_v[a * 4 + 3];
    let b0 = p64_v[b * 4 + 0];
    let b1 = p64_v[b * 4 + 1];
    let b2 = p64_v[b * 4 + 2];
    let b3 = p64_v[b * 4 + 3];
    let s0 = adc(a0, b0, 0);
    let s1 = adc(a1, b1, carry());
    let s2 = adc(a2, b2, carry());
    let s3 = adc(a3, b3, carry());
    let s4 = carry();
    let t0 = sbb(s0, P64_P0, 0);
    let t1 = sbb(s1, P64_P1, carry());
    let t2 = sbb(s2, 0, carry());
    let t3 = sbb(s3, P64_P3, carry());
    let t4 = sbb(s4, 0, carry());
    let m = wsub(0, carry());
    let n = not(m);
    p64_v[d * 4 + 0] = (s0 & m) | (t0 & n);
    p64_v[d * 4 + 1] = (s1 & m) | (t1 & n);
    p64_v[d * 4 + 2] = (s2 & m) | (t2 & n);
    p64_v[d * 4 + 3] = (s3 & m) | (t3 & n);
    return 0;
}

// d = a - b mod p (a, b < p).
// ct-public: d a b
fn ct_p64_sub(d: u64, a: u64, b: u64) -> u64 {
    let a0 = p64_v[a * 4 + 0];
    let a1 = p64_v[a * 4 + 1];
    let a2 = p64_v[a * 4 + 2];
    let a3 = p64_v[a * 4 + 3];
    let b0 = p64_v[b * 4 + 0];
    let b1 = p64_v[b * 4 + 1];
    let b2 = p64_v[b * 4 + 2];
    let b3 = p64_v[b * 4 + 3];
    let s0 = sbb(a0, b0, 0);
    let s1 = sbb(a1, b1, carry());
    let s2 = sbb(a2, b2, carry());
    let s3 = sbb(a3, b3, carry());
    let m = wsub(0, carry());
    let k0 = m & P64_P0;
    let k1 = m & P64_P1;
    let k3 = m & P64_P3;
    s0 = adc(s0, k0, 0);
    s1 = adc(s1, k1, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, k3, carry());
    p64_v[d * 4 + 0] = s0;
    p64_v[d * 4 + 1] = s1;
    p64_v[d * 4 + 2] = s2;
    p64_v[d * 4 + 3] = s3;
    return 0;
}

// d = d mod p, canonical, for any d < 2^256.
// ct-public: d
fn ct_p64_reduce(d: u64) -> u64 {
    let s0 = p64_v[d * 4 + 0];
    let s1 = p64_v[d * 4 + 1];
    let s2 = p64_v[d * 4 + 2];
    let s3 = p64_v[d * 4 + 3];
    let t0 = sbb(s0, P64_P0, 0);
    let t1 = sbb(s1, P64_P1, carry());
    let t2 = sbb(s2, 0, carry());
    let t3 = sbb(s3, P64_P3, carry());
    let m = wsub(0, carry());
    let n = not(m);
    p64_v[d * 4 + 0] = (s0 & m) | (t0 & n);
    p64_v[d * 4 + 1] = (s1 & m) | (t1 & n);
    p64_v[d * 4 + 2] = (s2 & m) | (t2 & n);
    p64_v[d * 4 + 3] = (s3 & m) | (t3 & n);
    return 0;
}

// d = a.
// ct-public: d a
fn ct_p64_copy(d: u64, a: u64) -> u64 {
    let a0 = p64_v[a * 4 + 0];
    let a1 = p64_v[a * 4 + 1];
    let a2 = p64_v[a * 4 + 2];
    let a3 = p64_v[a * 4 + 3];
    p64_v[d * 4 + 0] = a0;
    p64_v[d * 4 + 1] = a1;
    p64_v[d * 4 + 2] = a2;
    p64_v[d * 4 + 3] = a3;
    return 0;
}

// Constant slots: R^2 mod p and 1.
fn p64_init() -> u64 {
    p64_v[P64_R2 * 4 + 0] = P64_R2_0;
    p64_v[P64_R2 * 4 + 1] = P64_R2_1;
    p64_v[P64_R2 * 4 + 2] = P64_R2_2;
    p64_v[P64_R2 * 4 + 3] = P64_R2_3;
    p64_v[P64_ONE * 4 + 0] = 1;
    p64_v[P64_ONE * 4 + 1] = 0;
    p64_v[P64_ONE * 4 + 2] = 0;
    p64_v[P64_ONE * 4 + 3] = 0;
    return 0;
}

// d = a 2^256 mod p (a < p).
// ct-public: d a
fn ct_p64_tomont(d: u64, a: u64) -> u64 {
    ct_p64_mul(d, a, P64_R2);
    return 0;
}

// d = a 2^-256 mod p: out of Montgomery form.
// ct-public: d a
fn ct_p64_frommont(d: u64, a: u64) -> u64 {
    ct_p64_mul(d, a, P64_ONE);
    return 0;
}

// p64 slot d = p2f slot s (8 x 32-bit limbs, p256.tl).
// ct-public: d s
fn ct_p64_from32(d: u64, s: u64) -> u64 {
    p64_v[d * 4 + 0] = p2f[s * 8 + 0] | (p2f[s * 8 + 1] << 32);
    p64_v[d * 4 + 1] = p2f[s * 8 + 2] | (p2f[s * 8 + 3] << 32);
    p64_v[d * 4 + 2] = p2f[s * 8 + 4] | (p2f[s * 8 + 5] << 32);
    p64_v[d * 4 + 3] = p2f[s * 8 + 6] | (p2f[s * 8 + 7] << 32);
    return 0;
}

// p2f slot s = p64 slot d.
// ct-public: s d
fn ct_p64_to32(s: u64, d: u64) -> u64 {
    p2f[s * 8 + 0] = p64_v[d * 4 + 0] & 4294967295;
    p2f[s * 8 + 1] = p64_v[d * 4 + 0] >> 32;
    p2f[s * 8 + 2] = p64_v[d * 4 + 1] & 4294967295;
    p2f[s * 8 + 3] = p64_v[d * 4 + 1] >> 32;
    p2f[s * 8 + 4] = p64_v[d * 4 + 2] & 4294967295;
    p2f[s * 8 + 5] = p64_v[d * 4 + 2] >> 32;
    p2f[s * 8 + 6] = p64_v[d * 4 + 3] & 4294967295;
    p2f[s * 8 + 7] = p64_v[d * 4 + 3] >> 32;
    return 0;
}
@legacy;

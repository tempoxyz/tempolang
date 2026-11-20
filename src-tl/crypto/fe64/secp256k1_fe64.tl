// Straight-line limb code (once generated, now maintained as source).
// secp256k1 base field p = 2^256 - 2^32 - 977 on four 64-bit limbs, constant
// time, for the register-allocating tl0 compiler (selfhost4: mulhi, adc,
// sbb, carry, not). An element is a slot of fe64_v: fe64_v[s * 4 + i] is limb
// i, least significant first. mul / sqr / add / sub take inputs below 2^256
// (mul, sqr) or below p (add, sub) and return fully reduced results; reduce
// canonicalizes any value below 2^256. Reduction uses the special form:
// 2^256 = C (mod p), C = 2^32 + 977. fe64_from32 / fe64_to32 convert from /
// to secp256k1.tl's 8 x 32-bit skf slots (link after secp256k1.tl).
// Kept in src-tl/crypto/fe64/ (outside clash.sh's crypto/*.tl glob) until the
// default compiler has the intrinsics. Every ct_ function passes ctlint.
const FE64_C977 = 4294968273;
const FE64_NSLOT = 64;
var fe64_v: [u64; 256];

// d = a * b mod p (d may alias a or b).
// ct-public: d a b
@total @pre(d <= 63 && a <= 63 && b <= 63) fn ct_fe64_mul(d: u64, a: u64, b: u64) -> u64 {
    let a0 = fe64_v[a * 4 + 0];
    let a1 = fe64_v[a * 4 + 1];
    let a2 = fe64_v[a * 4 + 2];
    let a3 = fe64_v[a * 4 + 3];
    let b0 = fe64_v[b * 4 + 0];
    let b1 = fe64_v[b * 4 + 1];
    let b2 = fe64_v[b * 4 + 2];
    let b3 = fe64_v[b * 4 + 3];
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
    let l0 = wmul(r4, FE64_C977);
    let h0 = mulhi(r4, FE64_C977);
    let l1 = wmul(r5, FE64_C977);
    let h1 = mulhi(r5, FE64_C977);
    let l2 = wmul(r6, FE64_C977);
    let h2 = mulhi(r6, FE64_C977);
    let l3 = wmul(r7, FE64_C977);
    let h3 = mulhi(r7, FE64_C977);
    let s0 = adc(r0, l0, 0);
    let s1 = adc(r1, l1, carry());
    let s2 = adc(r2, l2, carry());
    let s3 = adc(r3, l3, carry());
    let s4 = carry();
    s1 = adc(s1, h0, 0);
    s2 = adc(s2, h1, carry());
    s3 = adc(s3, h2, carry());
    s4 = s4 + h3 + carry();
    l0 = wmul(s4, FE64_C977);
    h0 = mulhi(s4, FE64_C977);
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, h0, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, 0, carry());
    l0 = wsub(0, carry()) & FE64_C977;
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, 0, carry());
    let t0 = adc(s0, FE64_C977, 0);
    let t1 = adc(s1, 0, carry());
    let t2 = adc(s2, 0, carry());
    let t3 = adc(s3, 0, carry());
    let m = wsub(0, carry());
    let n = not(m);
    fe64_v[d * 4 + 0] = (t0 & m) | (s0 & n);
    fe64_v[d * 4 + 1] = (t1 & m) | (s1 & n);
    fe64_v[d * 4 + 2] = (t2 & m) | (s2 & n);
    fe64_v[d * 4 + 3] = (t3 & m) | (s3 & n);
    return 0;
}

// d = a^2 mod p.
// ct-public: d a
fn ct_fe64_sqr(d: u64, a: u64) -> u64 {
    let a0 = fe64_v[a * 4 + 0];
    let a1 = fe64_v[a * 4 + 1];
    let a2 = fe64_v[a * 4 + 2];
    let a3 = fe64_v[a * 4 + 3];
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
    let l0 = wmul(r4, FE64_C977);
    let h0 = mulhi(r4, FE64_C977);
    let l1 = wmul(r5, FE64_C977);
    let h1 = mulhi(r5, FE64_C977);
    let l2 = wmul(r6, FE64_C977);
    let h2 = mulhi(r6, FE64_C977);
    let l3 = wmul(r7, FE64_C977);
    let h3 = mulhi(r7, FE64_C977);
    let s0 = adc(r0, l0, 0);
    let s1 = adc(r1, l1, carry());
    let s2 = adc(r2, l2, carry());
    let s3 = adc(r3, l3, carry());
    let s4 = carry();
    s1 = adc(s1, h0, 0);
    s2 = adc(s2, h1, carry());
    s3 = adc(s3, h2, carry());
    s4 = s4 + h3 + carry();
    l0 = wmul(s4, FE64_C977);
    h0 = mulhi(s4, FE64_C977);
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, h0, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, 0, carry());
    l0 = wsub(0, carry()) & FE64_C977;
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, 0, carry());
    let t0 = adc(s0, FE64_C977, 0);
    let t1 = adc(s1, 0, carry());
    let t2 = adc(s2, 0, carry());
    let t3 = adc(s3, 0, carry());
    let m = wsub(0, carry());
    let n = not(m);
    fe64_v[d * 4 + 0] = (t0 & m) | (s0 & n);
    fe64_v[d * 4 + 1] = (t1 & m) | (s1 & n);
    fe64_v[d * 4 + 2] = (t2 & m) | (s2 & n);
    fe64_v[d * 4 + 3] = (t3 & m) | (s3 & n);
    return 0;
}

// d = a + b mod p (a, b < p).
// ct-public: d a b
fn ct_fe64_add(d: u64, a: u64, b: u64) -> u64 {
    let a0 = fe64_v[a * 4 + 0];
    let a1 = fe64_v[a * 4 + 1];
    let a2 = fe64_v[a * 4 + 2];
    let a3 = fe64_v[a * 4 + 3];
    let b0 = fe64_v[b * 4 + 0];
    let b1 = fe64_v[b * 4 + 1];
    let b2 = fe64_v[b * 4 + 2];
    let b3 = fe64_v[b * 4 + 3];
    let s0 = adc(a0, b0, 0);
    let s1 = adc(a1, b1, carry());
    let s2 = adc(a2, b2, carry());
    let s3 = adc(a3, b3, carry());
    let s4 = carry();
    let t0 = adc(s0, FE64_C977, 0);
    let t1 = adc(s1, 0, carry());
    let t2 = adc(s2, 0, carry());
    let t3 = adc(s3, 0, carry());
    let m = wsub(0, s4 | carry());
    let n = not(m);
    fe64_v[d * 4 + 0] = (t0 & m) | (s0 & n);
    fe64_v[d * 4 + 1] = (t1 & m) | (s1 & n);
    fe64_v[d * 4 + 2] = (t2 & m) | (s2 & n);
    fe64_v[d * 4 + 3] = (t3 & m) | (s3 & n);
    return 0;
}

// d = a - b mod p (a, b < p).
// ct-public: d a b
fn ct_fe64_sub(d: u64, a: u64, b: u64) -> u64 {
    let a0 = fe64_v[a * 4 + 0];
    let a1 = fe64_v[a * 4 + 1];
    let a2 = fe64_v[a * 4 + 2];
    let a3 = fe64_v[a * 4 + 3];
    let b0 = fe64_v[b * 4 + 0];
    let b1 = fe64_v[b * 4 + 1];
    let b2 = fe64_v[b * 4 + 2];
    let b3 = fe64_v[b * 4 + 3];
    let s0 = sbb(a0, b0, 0);
    let s1 = sbb(a1, b1, carry());
    let s2 = sbb(a2, b2, carry());
    let s3 = sbb(a3, b3, carry());
    let k = wsub(0, carry()) & FE64_C977;
    s0 = sbb(s0, k, 0);
    s1 = sbb(s1, 0, carry());
    s2 = sbb(s2, 0, carry());
    s3 = sbb(s3, 0, carry());
    fe64_v[d * 4 + 0] = s0;
    fe64_v[d * 4 + 1] = s1;
    fe64_v[d * 4 + 2] = s2;
    fe64_v[d * 4 + 3] = s3;
    return 0;
}

// d = d mod p, canonical, for any d < 2^256.
// ct-public: d
fn ct_fe64_reduce(d: u64) -> u64 {
    let s0 = fe64_v[d * 4 + 0];
    let s1 = fe64_v[d * 4 + 1];
    let s2 = fe64_v[d * 4 + 2];
    let s3 = fe64_v[d * 4 + 3];
    let t0 = adc(s0, FE64_C977, 0);
    let t1 = adc(s1, 0, carry());
    let t2 = adc(s2, 0, carry());
    let t3 = adc(s3, 0, carry());
    let m = wsub(0, carry());
    let n = not(m);
    fe64_v[d * 4 + 0] = (t0 & m) | (s0 & n);
    fe64_v[d * 4 + 1] = (t1 & m) | (s1 & n);
    fe64_v[d * 4 + 2] = (t2 & m) | (s2 & n);
    fe64_v[d * 4 + 3] = (t3 & m) | (s3 & n);
    return 0;
}

// d = a.
// ct-public: d a
fn ct_fe64_copy(d: u64, a: u64) -> u64 {
    let a0 = fe64_v[a * 4 + 0];
    let a1 = fe64_v[a * 4 + 1];
    let a2 = fe64_v[a * 4 + 2];
    let a3 = fe64_v[a * 4 + 3];
    fe64_v[d * 4 + 0] = a0;
    fe64_v[d * 4 + 1] = a1;
    fe64_v[d * 4 + 2] = a2;
    fe64_v[d * 4 + 3] = a3;
    return 0;
}

// fe64 slot d = skf slot s (8 x 32-bit limbs, secp256k1.tl).
// ct-public: d s
fn ct_fe64_from32(d: u64, s: u64) -> u64 {
    fe64_v[d * 4 + 0] = skf[s * 8 + 0] | (skf[s * 8 + 1] << 32);
    fe64_v[d * 4 + 1] = skf[s * 8 + 2] | (skf[s * 8 + 3] << 32);
    fe64_v[d * 4 + 2] = skf[s * 8 + 4] | (skf[s * 8 + 5] << 32);
    fe64_v[d * 4 + 3] = skf[s * 8 + 6] | (skf[s * 8 + 7] << 32);
    return 0;
}

// skf slot s = fe64 slot d.
// ct-public: s d
fn ct_fe64_to32(s: u64, d: u64) -> u64 {
    skf[s * 8 + 0] = fe64_v[d * 4 + 0] & 4294967295;
    skf[s * 8 + 1] = fe64_v[d * 4 + 0] >> 32;
    skf[s * 8 + 2] = fe64_v[d * 4 + 1] & 4294967295;
    skf[s * 8 + 3] = fe64_v[d * 4 + 1] >> 32;
    skf[s * 8 + 4] = fe64_v[d * 4 + 2] & 4294967295;
    skf[s * 8 + 5] = fe64_v[d * 4 + 2] >> 32;
    skf[s * 8 + 6] = fe64_v[d * 4 + 3] & 4294967295;
    skf[s * 8 + 7] = fe64_v[d * 4 + 3] >> 32;
    return 0;
}
@legacy;

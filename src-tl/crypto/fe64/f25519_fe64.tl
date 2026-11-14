// Straight-line limb code (once generated, now maintained as source).
// The field 2^255 - 19 on four 64-bit limbs, constant time, for the
// register-allocating tl0 compiler (selfhost4: mulhi, adc, sbb, carry, not).
// An element is a slot of f25_v (limb i at f25_v[s * 4 + i], least
// significant first) holding any value below 2^256 (weakly reduced): mul,
// sqr, add and sub accept and return such values, folding 2^256 = 38;
// reduce makes a slot canonical (below p). frombytes / tobytes read and
// write 32 little-endian bytes at an arena address (bit 255 ignored on
// input, as x25519.tl does), so the ops can be checked against x25519.tl.
// Kept in src-tl/crypto/fe64/ (outside clash.sh's crypto/*.tl glob) until the
// default compiler has the intrinsics. Every ct_ function passes ctlint.
const F25_NSLOT = 64;
const F25_M63 = 9223372036854775807;
var f25_v: [u64; 256];

// d = a * b, weakly reduced (d may alias a or b).
// ct-public: d a b
fn ct_f25_mul(d: u64, a: u64, b: u64) -> u64 {
    let a0 = f25_v[a * 4 + 0];
    let a1 = f25_v[a * 4 + 1];
    let a2 = f25_v[a * 4 + 2];
    let a3 = f25_v[a * 4 + 3];
    let b0 = f25_v[b * 4 + 0];
    let b1 = f25_v[b * 4 + 1];
    let b2 = f25_v[b * 4 + 2];
    let b3 = f25_v[b * 4 + 3];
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
    let l0 = wmul(r4, 38);
    let h0 = mulhi(r4, 38);
    let l1 = wmul(r5, 38);
    let h1 = mulhi(r5, 38);
    let l2 = wmul(r6, 38);
    let h2 = mulhi(r6, 38);
    let l3 = wmul(r7, 38);
    let h3 = mulhi(r7, 38);
    let s0 = adc(r0, l0, 0);
    let s1 = adc(r1, l1, carry());
    let s2 = adc(r2, l2, carry());
    let s3 = adc(r3, l3, carry());
    let s4 = carry();
    s1 = adc(s1, h0, 0);
    s2 = adc(s2, h1, carry());
    s3 = adc(s3, h2, carry());
    s4 = s4 + h3 + carry();
    l0 = wmul(s4, 38);
    h0 = mulhi(s4, 38);
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, h0, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, 0, carry());
    l0 = wsub(0, carry()) & 38;
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, 0, carry());
    f25_v[d * 4 + 0] = s0;
    f25_v[d * 4 + 1] = s1;
    f25_v[d * 4 + 2] = s2;
    f25_v[d * 4 + 3] = s3;
    return 0;
}

// d = a^2, weakly reduced.
// ct-public: d a
fn ct_f25_sqr(d: u64, a: u64) -> u64 {
    let a0 = f25_v[a * 4 + 0];
    let a1 = f25_v[a * 4 + 1];
    let a2 = f25_v[a * 4 + 2];
    let a3 = f25_v[a * 4 + 3];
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
    let l0 = wmul(r4, 38);
    let h0 = mulhi(r4, 38);
    let l1 = wmul(r5, 38);
    let h1 = mulhi(r5, 38);
    let l2 = wmul(r6, 38);
    let h2 = mulhi(r6, 38);
    let l3 = wmul(r7, 38);
    let h3 = mulhi(r7, 38);
    let s0 = adc(r0, l0, 0);
    let s1 = adc(r1, l1, carry());
    let s2 = adc(r2, l2, carry());
    let s3 = adc(r3, l3, carry());
    let s4 = carry();
    s1 = adc(s1, h0, 0);
    s2 = adc(s2, h1, carry());
    s3 = adc(s3, h2, carry());
    s4 = s4 + h3 + carry();
    l0 = wmul(s4, 38);
    h0 = mulhi(s4, 38);
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, h0, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, 0, carry());
    l0 = wsub(0, carry()) & 38;
    s0 = adc(s0, l0, 0);
    s1 = adc(s1, 0, carry());
    f25_v[d * 4 + 0] = s0;
    f25_v[d * 4 + 1] = s1;
    f25_v[d * 4 + 2] = s2;
    f25_v[d * 4 + 3] = s3;
    return 0;
}

// d = a + b, weakly reduced.
// ct-public: d a b
fn ct_f25_add(d: u64, a: u64, b: u64) -> u64 {
    let a0 = f25_v[a * 4 + 0];
    let a1 = f25_v[a * 4 + 1];
    let a2 = f25_v[a * 4 + 2];
    let a3 = f25_v[a * 4 + 3];
    let b0 = f25_v[b * 4 + 0];
    let b1 = f25_v[b * 4 + 1];
    let b2 = f25_v[b * 4 + 2];
    let b3 = f25_v[b * 4 + 3];
    let s0 = adc(a0, b0, 0);
    let s1 = adc(a1, b1, carry());
    let s2 = adc(a2, b2, carry());
    let s3 = adc(a3, b3, carry());
    let k = wsub(0, carry()) & 38;
    s0 = adc(s0, k, 0);
    s1 = adc(s1, 0, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, 0, carry());
    k = wsub(0, carry()) & 38;
    s0 = adc(s0, k, 0);
    s1 = adc(s1, 0, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, 0, carry());
    f25_v[d * 4 + 0] = s0;
    f25_v[d * 4 + 1] = s1;
    f25_v[d * 4 + 2] = s2;
    f25_v[d * 4 + 3] = s3;
    return 0;
}

// d = a - b, weakly reduced.
// ct-public: d a b
fn ct_f25_sub(d: u64, a: u64, b: u64) -> u64 {
    let a0 = f25_v[a * 4 + 0];
    let a1 = f25_v[a * 4 + 1];
    let a2 = f25_v[a * 4 + 2];
    let a3 = f25_v[a * 4 + 3];
    let b0 = f25_v[b * 4 + 0];
    let b1 = f25_v[b * 4 + 1];
    let b2 = f25_v[b * 4 + 2];
    let b3 = f25_v[b * 4 + 3];
    let s0 = sbb(a0, b0, 0);
    let s1 = sbb(a1, b1, carry());
    let s2 = sbb(a2, b2, carry());
    let s3 = sbb(a3, b3, carry());
    let k = wsub(0, carry()) & 38;
    s0 = sbb(s0, k, 0);
    s1 = sbb(s1, 0, carry());
    s2 = sbb(s2, 0, carry());
    s3 = sbb(s3, 0, carry());
    k = wsub(0, carry()) & 38;
    s0 = sbb(s0, k, 0);
    s1 = sbb(s1, 0, carry());
    s2 = sbb(s2, 0, carry());
    s3 = sbb(s3, 0, carry());
    f25_v[d * 4 + 0] = s0;
    f25_v[d * 4 + 1] = s1;
    f25_v[d * 4 + 2] = s2;
    f25_v[d * 4 + 3] = s3;
    return 0;
}

// d = d mod p, canonical, for any d < 2^256.
// ct-public: d
fn ct_f25_reduce(d: u64) -> u64 {
    let s0 = f25_v[d * 4 + 0];
    let s1 = f25_v[d * 4 + 1];
    let s2 = f25_v[d * 4 + 2];
    let s3 = f25_v[d * 4 + 3];
    let k = (s3 >> 63) * 19;
    s3 = s3 & F25_M63;
    s0 = adc(s0, k, 0);
    s1 = adc(s1, 0, carry());
    s2 = adc(s2, 0, carry());
    s3 = adc(s3, 0, carry());
    let t0 = adc(s0, 19, 0);
    let t1 = adc(s1, 0, carry());
    let t2 = adc(s2, 0, carry());
    let t3 = adc(s3, 0, carry());
    let m = wsub(0, t3 >> 63);
    t3 = t3 & F25_M63;
    let n = not(m);
    f25_v[d * 4 + 0] = (t0 & m) | (s0 & n);
    f25_v[d * 4 + 1] = (t1 & m) | (s1 & n);
    f25_v[d * 4 + 2] = (t2 & m) | (s2 & n);
    f25_v[d * 4 + 3] = (t3 & m) | (s3 & n);
    return 0;
}

// d = a.
// ct-public: d a
fn ct_f25_copy(d: u64, a: u64) -> u64 {
    let a0 = f25_v[a * 4 + 0];
    let a1 = f25_v[a * 4 + 1];
    let a2 = f25_v[a * 4 + 2];
    let a3 = f25_v[a * 4 + 3];
    f25_v[d * 4 + 0] = a0;
    f25_v[d * 4 + 1] = a1;
    f25_v[d * 4 + 2] = a2;
    f25_v[d * 4 + 3] = a3;
    return 0;
}

// Slot d from the 32 little-endian bytes at arena address a, bit 255 ignored.
// ct-public: d a
fn ct_f25_frombytes(d: u64, a: u64) -> u64 {
    f25_v[d * 4 + 0] = load64(a + 0);
    f25_v[d * 4 + 1] = load64(a + 8);
    f25_v[d * 4 + 2] = load64(a + 16);
    f25_v[d * 4 + 3] = load64(a + 24) & F25_M63;
    return 0;
}

// Slot d made canonical and stored as 32 little-endian bytes at out.
// ct-public: out d
fn ct_f25_tobytes(out: u64, d: u64) -> u64 {
    ct_f25_reduce(d);
    store64(out + 0, f25_v[d * 4 + 0]);
    store64(out + 8, f25_v[d * 4 + 1]);
    store64(out + 16, f25_v[d * 4 + 2]);
    store64(out + 24, f25_v[d * 4 + 3]);
    return 0;
}
@legacy;

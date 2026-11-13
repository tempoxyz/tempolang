// Generated once from a template (the generator is gone): edit this file directly.
// P-384 (secp384r1) ECDSA verification and SHA-384 (FIPS 180-4) in tl0, for
// the Tempo node's precompiles (pc).
//
// API (byte strings are arena addresses of big-endian bytes):
//   sha384(src, n, out48): SHA-384 of n bytes at src into 48 bytes at out48;
//     returns 0.
//   p384_verify(hash48, r48, s48, x48, y48): ECDSA over NIST P-384 of a
//     48-byte digest (e = digest mod n), signature (r, s), affine public key
//     (x, y). Returns 0 valid, 2 invalid. No low-s rule (high-s accepted).
//     Rejects r or s == 0 or >= n, x or y >= p, a key not on the curve (the
//     point at infinity has no affine encoding: (0, 0) is not on the curve),
//     R = u1 G + u2 Q at infinity, and x(R) mod n != r.
//
// Representation: a slot of the limb pool p384f is twelve 32-bit limbs,
// little-endian, in u64 words, fully reduced. Field elements mod p and
// scalars mod n are multiplied in Montgomery form (R = 2^384) by straight-line
// CIOS code (p384_fmul, p384_nmul) generated, together with the constant
// tables, by a Python generator (header of the generated block). Public data
// only, so everything is variable-time.
//
// u1 G + u2 Q: 96 rounds of four doublings with 4-bit fixed windows, adding
// jG from a constant affine table (mixed additions) and jQ from a per-call
// Jacobian table, j = 1..15. s^-1 = s^(n-2) mod n.
//
// Names are prefixed p384_ / P384_ / s384_ / S384_ (plus sha384) so the file
// concatenates with rt.tl and the rest of the node.

const S384_M32 = 4294967295;

// Constant slots.
const P384_P = 0;
const P384_N = 1;
const P384_ZERO = 2;
const P384_ONE = 3;
const P384_R2P = 4;    // R^2 mod p
const P384_R2N = 5;    // R^2 mod n
const P384_BM = 6;     // b, Montgomery
const P384_ONEM = 7;   // 1, Montgomery mod p
const P384_NM2 = 8;    // n - 2
const P384_PMN = 9;    // p - n
const P384_ONENM = 10; // 1, Montgomery mod n

// Verification slots.
const P384_E = 16;
const P384_R = 17;
const P384_S = 18;
const P384_X = 19;
const P384_Y = 20;
const P384_W = 21;
const P384_U1 = 22;
const P384_U2 = 23;
const P384_T1 = 24;
const P384_T2 = 25;
const P384_T3 = 26;
const P384_XM = 27;
const P384_YM = 28;

// Points: three consecutive slots X, Y, Z (Jacobian, Montgomery); Z = 0 is
// infinity.
const P384_PT = 32;    // point-op temporaries 32..55
const P384_ACC = 60;
const P384_QTAB = 64;  // jQ at P384_QTAB + 3 j, j = 1..15 (67..111)
const P384_GTAB = 112; // jG at P384_GTAB + 3 j, j = 1..15 (115..159), affine, Z = 1

var p384f: [u64; 1920];
var p384_ready: u64;
var p384_nver: u64;

var s384k: [u64; 80];
var s384h: [u64; 8];
var s384w: [u64; 80];
var s384blk: [u8; 128];
var s384_ready: u64;

fn p384_set(d: u64, l0: u64, l1: u64, l2: u64, l3: u64, l4: u64, l5: u64, l6: u64, l7: u64, l8: u64, l9: u64, l10: u64, l11: u64) -> u64 {
    let o = d * 12;
    p384f[o] = l0;
    p384f[o + 1] = l1;
    p384f[o + 2] = l2;
    p384f[o + 3] = l3;
    p384f[o + 4] = l4;
    p384f[o + 5] = l5;
    p384f[o + 6] = l6;
    p384f[o + 7] = l7;
    p384f[o + 8] = l8;
    p384f[o + 9] = l9;
    p384f[o + 10] = l10;
    p384f[o + 11] = l11;
    return 0;
}

fn p384_init() -> u64 {
    if p384_ready == 1 {
        return 0;
    }
    p384_consts();
    p384_ready = 1;
    return 0;
}

// ---- limb helpers ----

fn p384_copy(d: u64, a: u64) -> u64 {
    let i = 0;
    while i < 12 fuel 12 {
        p384f[d * 12 + i] = p384f[a * 12 + i];
        i = i + 1;
    }
    return 0;
}

fn p384_iszero(a: u64) -> u64 {
    let i = 0;
    let o = 0;
    while i < 12 fuel 12 {
        o = o | p384f[a * 12 + i];
        i = i + 1;
    }
    if o == 0 {
        return 1;
    }
    return 0;
}

fn p384_eq(a: u64, b: u64) -> u64 {
    let i = 0;
    let o = 0;
    while i < 12 fuel 12 {
        o = o | (p384f[a * 12 + i] ^ p384f[b * 12 + i]);
        i = i + 1;
    }
    if o == 0 {
        return 1;
    }
    return 0;
}

// 1 if a < b as 384-bit integers.
fn p384_lt(a: u64, b: u64) -> u64 {
    let i = 12;
    while i > 0 fuel 12 {
        i = i - 1;
        let x = p384f[a * 12 + i];
        let y = p384f[b * 12 + i];
        if x < y {
            return 1;
        }
        if x > y {
            return 0;
        }
    }
    return 0;
}

// d = a + b mod m (a, b < m); d may alias a or b.
fn p384_add(d: u64, a: u64, b: u64, m: u64) -> u64 {
    let i = 0;
    let c = 0;
    while i < 12 fuel 12 {
        let v = p384f[a * 12 + i] + p384f[b * 12 + i] + c;
        p384f[P384_PT * 12 + 276 + i] = v & S384_M32;
        c = v >> 32;
        i = i + 1;
    }
    // trial subtraction into d
    let t = P384_PT * 12 + 276;
    let bw = 0;
    i = 0;
    while i < 12 fuel 12 {
        let r = wsub(wsub(p384f[t + i], p384f[m * 12 + i]), bw);
        bw = r >> 63;
        p384f[t + 12 + i] = r & S384_M32;
        i = i + 1;
    }
    let from = t;
    if c == 1 || bw == 0 {
        from = t + 12;
    }
    i = 0;
    while i < 12 fuel 12 {
        p384f[d * 12 + i] = p384f[from + i];
        i = i + 1;
    }
    return 0;
}

// d = a - b mod m (a, b < m); d may alias a or b.
fn p384_sub(d: u64, a: u64, b: u64, m: u64) -> u64 {
    let i = 0;
    let bw = 0;
    while i < 12 fuel 12 {
        let r = wsub(wsub(p384f[a * 12 + i], p384f[b * 12 + i]), bw);
        bw = r >> 63;
        p384f[d * 12 + i] = r & S384_M32;
        i = i + 1;
    }
    if bw == 1 {
        let c = 0;
        i = 0;
        while i < 12 fuel 12 {
            let v = p384f[d * 12 + i] + p384f[m * 12 + i] + c;
            p384f[d * 12 + i] = v & S384_M32;
            c = v >> 32;
            i = i + 1;
        }
    }
    return 0;
}

fn p384_fadd(d: u64, a: u64, b: u64) -> u64 {
    return p384_add(d, a, b, P384_P);
}

fn p384_fsub(d: u64, a: u64, b: u64) -> u64 {
    return p384_sub(d, a, b, P384_P);
}

fn p384_fsqr(d: u64, a: u64) -> u64 {
    return p384_fmul(d, a, a);
}

// Bit k of slot a.
fn p384_bit(a: u64, k: u64) -> u64 {
    return (p384f[a * 12 + (k >> 5)] >> (k & 31)) & 1;
}

// d = a^(n-2) mod n, a and d Montgomery mod n (a != 0).
fn p384_sinv(d: u64, a: u64) -> u64 {
    let acc = P384_T3;
    p384_copy(acc, P384_ONENM);
    let k = 384;
    while k > 0 fuel 384 {
        k = k - 1;
        p384_nmul(acc, acc, acc);
        if p384_bit(P384_NM2, k) == 1 {
            p384_nmul(acc, acc, a);
        }
    }
    p384_copy(d, acc);
    return 0;
}

// ---- points on y^2 = x^3 - 3x + b ----

fn p384_pt_inf(q: u64) -> u64 {
    p384_copy(q, P384_ONEM);
    p384_copy(q + 1, P384_ONEM);
    p384_copy(q + 2, P384_ZERO);
    return 0;
}

fn p384_pt_copy(q: u64, p: u64) -> u64 {
    p384_copy(q, p);
    p384_copy(q + 1, p + 1);
    p384_copy(q + 2, p + 2);
    return 0;
}

// q = 2p (dbl-2001-b, a = -3); q may alias p. Infinity stays infinity
// (Z3 = 2 Y Z); P-384 has prime order, so no point has Y = 0.
fn p384_pt_dbl(q: u64, p: u64) -> u64 {
    let delta = P384_PT;
    let gamma = P384_PT + 1;
    let beta = P384_PT + 2;
    let alpha = P384_PT + 3;
    let t = P384_PT + 4;
    let u = P384_PT + 5;
    p384_fsqr(delta, p + 2);
    p384_fsqr(gamma, p + 1);
    p384_fmul(beta, p, gamma);
    p384_fsub(t, p, delta);
    p384_fadd(u, p, delta);
    p384_fmul(t, t, u);
    p384_fadd(alpha, t, t);
    p384_fadd(alpha, alpha, t);
    // Z3 = (Y + Z)^2 - gamma - delta
    p384_fadd(t, p + 1, p + 2);
    p384_fsqr(t, t);
    p384_fsub(t, t, gamma);
    p384_fsub(q + 2, t, delta);
    // X3 = alpha^2 - 8 beta
    p384_fadd(beta, beta, beta);
    p384_fadd(beta, beta, beta);
    p384_fsqr(t, alpha);
    p384_fsub(t, t, beta);
    p384_fsub(q, t, beta);
    // Y3 = alpha (4 beta - X3) - 8 gamma^2
    p384_fsub(u, beta, q);
    p384_fmul(u, u, alpha);
    p384_fsqr(gamma, gamma);
    p384_fadd(gamma, gamma, gamma);
    p384_fadd(gamma, gamma, gamma);
    p384_fadd(gamma, gamma, gamma);
    p384_fsub(q + 1, u, gamma);
    return 0;
}

// q = p1 + p2 (add-1998-cmo-2), branching on the special cases, mixed when
// p2 has Z = 1 (Montgomery one). q may alias p1 or p2.
fn p384_pt_add(q: u64, p1: u64, p2: u64) -> u64 {
    if p384_iszero(p1 + 2) == 1 {
        p384_pt_copy(q, p2);
        return 0;
    }
    if p384_iszero(p2 + 2) == 1 {
        p384_pt_copy(q, p1);
        return 0;
    }
    let z1z1 = P384_PT + 8;
    let z2z2 = P384_PT + 9;
    let u1 = P384_PT + 10;
    let u2 = P384_PT + 11;
    let s1 = P384_PT + 12;
    let s2 = P384_PT + 13;
    let h = P384_PT + 14;
    let r = P384_PT + 15;
    let h2 = P384_PT + 16;
    let h3 = P384_PT + 17;
    let v = P384_PT + 18;
    let x3 = P384_PT + 19;
    let w = P384_PT + 20;
    let mixed = p384_eq(p2 + 2, P384_ONEM);
    p384_fsqr(z1z1, p1 + 2);
    if mixed == 1 {
        p384_copy(u1, p1);
        p384_copy(s1, p1 + 1);
    } else {
        p384_fsqr(z2z2, p2 + 2);
        p384_fmul(u1, p1, z2z2);
        p384_fmul(s1, p1 + 1, p2 + 2);
        p384_fmul(s1, s1, z2z2);
    }
    p384_fmul(u2, p2, z1z1);
    p384_fmul(s2, p2 + 1, p1 + 2);
    p384_fmul(s2, s2, z1z1);
    p384_fsub(h, u2, u1);
    p384_fsub(r, s2, s1);
    if p384_iszero(h) == 1 {
        if p384_iszero(r) == 1 {
            p384_pt_dbl(q, p1);
            return 0;
        }
        p384_pt_inf(q);
        return 0;
    }
    p384_fsqr(h2, h);
    p384_fmul(h3, h, h2);
    p384_fmul(v, u1, h2);
    p384_fsqr(x3, r);
    p384_fsub(x3, x3, h3);
    p384_fsub(x3, x3, v);
    p384_fsub(x3, x3, v);
    if mixed == 1 {
        p384_fmul(q + 2, p1 + 2, h);
    } else {
        p384_fmul(w, p1 + 2, p2 + 2);
        p384_fmul(q + 2, w, h);
    }
    p384_fsub(w, v, x3);
    p384_fmul(w, w, r);
    p384_fmul(s1, s1, h3);
    p384_fsub(q + 1, w, s1);
    p384_copy(q, x3);
    return 0;
}

// The 4-bit window k (bits 4k..4k+3) of slot a.
fn p384_nib(a: u64, k: u64) -> u64 {
    return (p384f[a * 12 + (k >> 3)] >> ((k & 7) * 4)) & 15;
}

// P384_ACC = u1 G + u2 Q, with Q (Montgomery, Z = 1) at P384_QTAB + 3.
fn p384_shamir(u1: u64, u2: u64) -> u64 {
    let q = P384_QTAB;
    p384_pt_dbl(q + 6, q + 3);
    let j = 3;
    while j < 16 fuel 16 {
        p384_pt_add(q + 3 * j, q + 3 * (j - 1), q + 3);
        j = j + 1;
    }
    p384_pt_inf(P384_ACC);
    let k = 96;
    while k > 0 fuel 96 {
        k = k - 1;
        if p384_iszero(P384_ACC + 2) == 0 {
            p384_pt_dbl(P384_ACC, P384_ACC);
            p384_pt_dbl(P384_ACC, P384_ACC);
            p384_pt_dbl(P384_ACC, P384_ACC);
            p384_pt_dbl(P384_ACC, P384_ACC);
        }
        let d1 = p384_nib(u1, k);
        if d1 != 0 {
            p384_pt_add(P384_ACC, P384_ACC, P384_GTAB + 3 * d1);
        }
        let d2 = p384_nib(u2, k);
        if d2 != 0 {
            p384_pt_add(P384_ACC, P384_ACC, q + 3 * d2);
        }
    }
    return 0;
}

// Big-endian 48 bytes at arena address a -> slot d.
fn p384_load(d: u64, a: u64) -> u64 {
    let k = 0;
    while k < 12 fuel 12 {
        let o = a + 44 - 4 * k;
        p384f[d * 12 + k] = (load8(o) << 24) | (load8(o + 1) << 16) | (load8(o + 2) << 8) | load8(o + 3);
        k = k + 1;
    }
    return 0;
}

// ECDSA verification on slots P384_E (digest), P384_R, P384_S, P384_X,
// P384_Y. 0 valid, 2 invalid.
fn p384_verify_slots() -> u64 {
    p384_nver = p384_nver + 1;
    if p384_iszero(P384_S) == 1 || p384_lt(P384_S, P384_N) == 0 {
        return 2;
    }
    if p384_iszero(P384_R) == 1 || p384_lt(P384_R, P384_N) == 0 {
        return 2;
    }
    if p384_lt(P384_X, P384_P) == 0 || p384_lt(P384_Y, P384_P) == 0 {
        return 2;
    }
    // On the curve: y^2 == x^3 - 3x + b (Montgomery).
    p384_fmul(P384_XM, P384_X, P384_R2P);
    p384_fmul(P384_YM, P384_Y, P384_R2P);
    p384_fsqr(P384_T1, P384_YM);
    p384_fsqr(P384_T2, P384_XM);
    p384_fmul(P384_T2, P384_T2, P384_XM);
    p384_fsub(P384_T2, P384_T2, P384_XM);
    p384_fsub(P384_T2, P384_T2, P384_XM);
    p384_fsub(P384_T2, P384_T2, P384_XM);
    p384_fadd(P384_T2, P384_T2, P384_BM);
    if p384_eq(P384_T1, P384_T2) == 0 {
        return 2;
    }
    // e = digest mod n (n > 2^383, so one subtraction).
    if p384_lt(P384_E, P384_N) == 0 {
        p384_sub(P384_E, P384_E, P384_N, P384_N);
    }
    // w = s^-1 (Montgomery mod n); u1 = e w, u2 = r w come out plain.
    p384_nmul(P384_W, P384_S, P384_R2N);
    p384_sinv(P384_W, P384_W);
    p384_nmul(P384_U1, P384_E, P384_W);
    p384_nmul(P384_U2, P384_R, P384_W);
    let q = P384_QTAB + 3;
    p384_copy(q, P384_XM);
    p384_copy(q + 1, P384_YM);
    p384_copy(q + 2, P384_ONEM);
    p384_shamir(P384_U1, P384_U2);
    if p384_iszero(P384_ACC + 2) == 1 {
        return 2;
    }
    // x(R) mod n == r without inverting Z: X == r Z^2, or (r + n) Z^2 when
    // r + n < p.
    p384_fsqr(P384_T1, P384_ACC + 2);
    p384_fmul(P384_T3, P384_R, P384_R2P);
    p384_fmul(P384_T2, P384_T3, P384_T1);
    if p384_eq(P384_T2, P384_ACC) == 1 {
        return 0;
    }
    if p384_lt(P384_R, P384_PMN) == 1 {
        p384_add(P384_T3, P384_R, P384_N, P384_P);
        p384_fmul(P384_T3, P384_T3, P384_R2P);
        p384_fmul(P384_T2, P384_T3, P384_T1);
        if p384_eq(P384_T2, P384_ACC) == 1 {
            return 0;
        }
    }
    return 2;
}

fn p384_verify(hash48: u64, r48: u64, s48: u64, x48: u64, y48: u64) -> u64 {
    p384_init();
    p384_load(P384_E, hash48);
    p384_load(P384_R, r48);
    p384_load(P384_S, s48);
    p384_load(P384_X, x48);
    p384_load(P384_Y, y48);
    return p384_verify_slots();
}

// ---- SHA-384 (SHA-512 compression, 64-bit words) ----

fn s384_rotr(x: u64, n: u64) -> u64 {
    return (x >> n) | (x << (64 - n));
}

// One compression of s384blk into s384h.
fn s384_block() -> u64 {
    let t = 0;
    while t < 16 fuel 16 {
        let o = 8 * t;
        s384w[t] = (s384blk[o] << 56) | (s384blk[o + 1] << 48) | (s384blk[o + 2] << 40) | (s384blk[o + 3] << 32) | (s384blk[o + 4] << 24) | (s384blk[o + 5] << 16) | (s384blk[o + 6] << 8) | s384blk[o + 7];
        t = t + 1;
    }
    while t < 80 fuel 64 {
        let x = s384w[t - 15];
        let y = s384w[t - 2];
        let s0 = s384_rotr(x, 1) ^ s384_rotr(x, 8) ^ (x >> 7);
        let s1 = s384_rotr(y, 19) ^ s384_rotr(y, 61) ^ (y >> 6);
        s384w[t] = wadd(wadd(s384w[t - 16], s0), wadd(s384w[t - 7], s1));
        t = t + 1;
    }
    let a = s384h[0];
    let b = s384h[1];
    let c = s384h[2];
    let d = s384h[3];
    let e = s384h[4];
    let f = s384h[5];
    let g = s384h[6];
    let h = s384h[7];
    let i = 0;
    while i < 80 fuel 80 {
        let bs1 = s384_rotr(e, 14) ^ s384_rotr(e, 18) ^ s384_rotr(e, 41);
        let ch = (e & f) ^ ((e ^ 18446744073709551615) & g);
        let t1 = wadd(wadd(wadd(h, bs1), wadd(ch, s384k[i])), s384w[i]);
        let bs0 = s384_rotr(a, 28) ^ s384_rotr(a, 34) ^ s384_rotr(a, 39);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let t2 = wadd(bs0, maj);
        h = g;
        g = f;
        f = e;
        e = wadd(d, t1);
        d = c;
        c = b;
        b = a;
        a = wadd(t1, t2);
        i = i + 1;
    }
    s384h[0] = wadd(s384h[0], a);
    s384h[1] = wadd(s384h[1], b);
    s384h[2] = wadd(s384h[2], c);
    s384h[3] = wadd(s384h[3], d);
    s384h[4] = wadd(s384h[4], e);
    s384h[5] = wadd(s384h[5], f);
    s384h[6] = wadd(s384h[6], g);
    s384h[7] = wadd(s384h[7], h);
    return 0;
}

fn sha384(src: u64, n: u64, out48: u64) -> u64 {
    if s384_ready == 0 {
        s384_consts();
    }
    s384_iv();
    let fill = 0;
    let i = 0;
    while i < n fuel 1099511627776 {
        s384blk[fill] = load8(src + i);
        fill = fill + 1;
        if fill == 128 {
            s384_block();
            fill = 0;
        }
        i = i + 1;
    }
    s384blk[fill] = 0x80;
    fill = fill + 1;
    if fill > 112 {
        while fill < 128 fuel 128 {
            s384blk[fill] = 0;
            fill = fill + 1;
        }
        s384_block();
        fill = 0;
    }
    while fill < 120 fuel 128 {
        s384blk[fill] = 0;
        fill = fill + 1;
    }
    // 128-bit length; the high 64 bits hold n >> 61.
    let hi = n >> 61;
    let bits = n << 3;
    let k = 0;
    while k < 8 fuel 8 {
        s384blk[112 + k] = (hi >> (56 - 8 * k)) & 255;
        s384blk[120 + k] = (bits >> (56 - 8 * k)) & 255;
        k = k + 1;
    }
    s384_block();
    let j = 0;
    while j < 6 fuel 6 {
        let x = s384h[j];
        k = 0;
        while k < 8 fuel 8 {
            store8(out48 + 8 * j + k, (x >> (56 - 8 * k)) & 255);
            k = k + 1;
        }
        j = j + 1;
    }
    return 0;
}

// BEGIN GENERATED by p384 generator (see header): do not edit by hand.

// d = a * b / 2^384 mod p (Montgomery, CIOS, a, b < p).
fn p384_fmul(d: u64, a: u64, b: u64) -> u64 {
    let a0 = p384f[a * 12 + 0];
    let a1 = p384f[a * 12 + 1];
    let a2 = p384f[a * 12 + 2];
    let a3 = p384f[a * 12 + 3];
    let a4 = p384f[a * 12 + 4];
    let a5 = p384f[a * 12 + 5];
    let a6 = p384f[a * 12 + 6];
    let a7 = p384f[a * 12 + 7];
    let a8 = p384f[a * 12 + 8];
    let a9 = p384f[a * 12 + 9];
    let a10 = p384f[a * 12 + 10];
    let a11 = p384f[a * 12 + 11];
    let b0 = p384f[b * 12 + 0];
    let b1 = p384f[b * 12 + 1];
    let b2 = p384f[b * 12 + 2];
    let b3 = p384f[b * 12 + 3];
    let b4 = p384f[b * 12 + 4];
    let b5 = p384f[b * 12 + 5];
    let b6 = p384f[b * 12 + 6];
    let b7 = p384f[b * 12 + 7];
    let b8 = p384f[b * 12 + 8];
    let b9 = p384f[b * 12 + 9];
    let b10 = p384f[b * 12 + 10];
    let b11 = p384f[b * 12 + 11];
    let t0 = 0;
    let t1 = 0;
    let t2 = 0;
    let t3 = 0;
    let t4 = 0;
    let t5 = 0;
    let t6 = 0;
    let t7 = 0;
    let t8 = 0;
    let t9 = 0;
    let t10 = 0;
    let t11 = 0;
    let t12 = 0;
    let t13 = 0;
    let v = 0;
    let c = 0;
    let q = 0;
    // row 0
    v = t0 + a0 * b0;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b0 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b0 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b0 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b0 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b0 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b0 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b0 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b0 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b0 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b0 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b0 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 1
    v = t0 + a0 * b1;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b1 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b1 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b1 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b1 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b1 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b1 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b1 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b1 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b1 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b1 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b1 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 2
    v = t0 + a0 * b2;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b2 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b2 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b2 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b2 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b2 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b2 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b2 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b2 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b2 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b2 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 3
    v = t0 + a0 * b3;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b3 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b3 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b3 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b3 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b3 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b3 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b3 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b3 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b3 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b3 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b3 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 4
    v = t0 + a0 * b4;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b4 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b4 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b4 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b4 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b4 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b4 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b4 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b4 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b4 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b4 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b4 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 5
    v = t0 + a0 * b5;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b5 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b5 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b5 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b5 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b5 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b5 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b5 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b5 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b5 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b5 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b5 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 6
    v = t0 + a0 * b6;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b6 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b6 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b6 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b6 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b6 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b6 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b6 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b6 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b6 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b6 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b6 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 7
    v = t0 + a0 * b7;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b7 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b7 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b7 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b7 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b7 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b7 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b7 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b7 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b7 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b7 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b7 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 8
    v = t0 + a0 * b8;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b8 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b8 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b8 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b8 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b8 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b8 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b8 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b8 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b8 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b8 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b8 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 9
    v = t0 + a0 * b9;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b9 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b9 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b9 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b9 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b9 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b9 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b9 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b9 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b9 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b9 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b9 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 10
    v = t0 + a0 * b10;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b10 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b10 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b10 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b10 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b10 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b10 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b10 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b10 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b10 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b10 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b10 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 11
    v = t0 + a0 * b11;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b11 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b11 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b11 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b11 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b11 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b11 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b11 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b11 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b11 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b11 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b11 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = t0;
    v = t0 + q * S384_M32;
    c = v >> 32;
    v = t1 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 4294967295 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4294967294 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 4294967295 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    let bw = 0;
    let r0 = wsub(wsub(t0, 4294967295), bw);
    bw = r0 >> 63;
    let r1 = wsub(wsub(t1, 0), bw);
    bw = r1 >> 63;
    let r2 = wsub(wsub(t2, 0), bw);
    bw = r2 >> 63;
    let r3 = wsub(wsub(t3, 4294967295), bw);
    bw = r3 >> 63;
    let r4 = wsub(wsub(t4, 4294967294), bw);
    bw = r4 >> 63;
    let r5 = wsub(wsub(t5, 4294967295), bw);
    bw = r5 >> 63;
    let r6 = wsub(wsub(t6, 4294967295), bw);
    bw = r6 >> 63;
    let r7 = wsub(wsub(t7, 4294967295), bw);
    bw = r7 >> 63;
    let r8 = wsub(wsub(t8, 4294967295), bw);
    bw = r8 >> 63;
    let r9 = wsub(wsub(t9, 4294967295), bw);
    bw = r9 >> 63;
    let r10 = wsub(wsub(t10, 4294967295), bw);
    bw = r10 >> 63;
    let r11 = wsub(wsub(t11, 4294967295), bw);
    bw = r11 >> 63;
    if t12 != 0 || bw == 0 {
        p384f[d * 12 + 0] = r0 & S384_M32;
        p384f[d * 12 + 1] = r1 & S384_M32;
        p384f[d * 12 + 2] = r2 & S384_M32;
        p384f[d * 12 + 3] = r3 & S384_M32;
        p384f[d * 12 + 4] = r4 & S384_M32;
        p384f[d * 12 + 5] = r5 & S384_M32;
        p384f[d * 12 + 6] = r6 & S384_M32;
        p384f[d * 12 + 7] = r7 & S384_M32;
        p384f[d * 12 + 8] = r8 & S384_M32;
        p384f[d * 12 + 9] = r9 & S384_M32;
        p384f[d * 12 + 10] = r10 & S384_M32;
        p384f[d * 12 + 11] = r11 & S384_M32;
        return 0;
    }
    p384f[d * 12 + 0] = t0;
    p384f[d * 12 + 1] = t1;
    p384f[d * 12 + 2] = t2;
    p384f[d * 12 + 3] = t3;
    p384f[d * 12 + 4] = t4;
    p384f[d * 12 + 5] = t5;
    p384f[d * 12 + 6] = t6;
    p384f[d * 12 + 7] = t7;
    p384f[d * 12 + 8] = t8;
    p384f[d * 12 + 9] = t9;
    p384f[d * 12 + 10] = t10;
    p384f[d * 12 + 11] = t11;
    return 0;
}

// d = a * b / 2^384 mod n (Montgomery, CIOS, a, b < n).
fn p384_nmul(d: u64, a: u64, b: u64) -> u64 {
    let a0 = p384f[a * 12 + 0];
    let a1 = p384f[a * 12 + 1];
    let a2 = p384f[a * 12 + 2];
    let a3 = p384f[a * 12 + 3];
    let a4 = p384f[a * 12 + 4];
    let a5 = p384f[a * 12 + 5];
    let a6 = p384f[a * 12 + 6];
    let a7 = p384f[a * 12 + 7];
    let a8 = p384f[a * 12 + 8];
    let a9 = p384f[a * 12 + 9];
    let a10 = p384f[a * 12 + 10];
    let a11 = p384f[a * 12 + 11];
    let b0 = p384f[b * 12 + 0];
    let b1 = p384f[b * 12 + 1];
    let b2 = p384f[b * 12 + 2];
    let b3 = p384f[b * 12 + 3];
    let b4 = p384f[b * 12 + 4];
    let b5 = p384f[b * 12 + 5];
    let b6 = p384f[b * 12 + 6];
    let b7 = p384f[b * 12 + 7];
    let b8 = p384f[b * 12 + 8];
    let b9 = p384f[b * 12 + 9];
    let b10 = p384f[b * 12 + 10];
    let b11 = p384f[b * 12 + 11];
    let t0 = 0;
    let t1 = 0;
    let t2 = 0;
    let t3 = 0;
    let t4 = 0;
    let t5 = 0;
    let t6 = 0;
    let t7 = 0;
    let t8 = 0;
    let t9 = 0;
    let t10 = 0;
    let t11 = 0;
    let t12 = 0;
    let t13 = 0;
    let v = 0;
    let c = 0;
    let q = 0;
    // row 0
    v = t0 + a0 * b0;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b0 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b0 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b0 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b0 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b0 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b0 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b0 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b0 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b0 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b0 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b0 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 1
    v = t0 + a0 * b1;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b1 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b1 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b1 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b1 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b1 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b1 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b1 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b1 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b1 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b1 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b1 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 2
    v = t0 + a0 * b2;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b2 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b2 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b2 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b2 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b2 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b2 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b2 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b2 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b2 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b2 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b2 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 3
    v = t0 + a0 * b3;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b3 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b3 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b3 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b3 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b3 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b3 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b3 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b3 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b3 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b3 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b3 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 4
    v = t0 + a0 * b4;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b4 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b4 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b4 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b4 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b4 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b4 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b4 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b4 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b4 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b4 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b4 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 5
    v = t0 + a0 * b5;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b5 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b5 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b5 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b5 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b5 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b5 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b5 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b5 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b5 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b5 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b5 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 6
    v = t0 + a0 * b6;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b6 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b6 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b6 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b6 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b6 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b6 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b6 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b6 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b6 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b6 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b6 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 7
    v = t0 + a0 * b7;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b7 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b7 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b7 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b7 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b7 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b7 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b7 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b7 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b7 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b7 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b7 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 8
    v = t0 + a0 * b8;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b8 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b8 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b8 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b8 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b8 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b8 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b8 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b8 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b8 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b8 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b8 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 9
    v = t0 + a0 * b9;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b9 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b9 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b9 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b9 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b9 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b9 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b9 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b9 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b9 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b9 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b9 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 10
    v = t0 + a0 * b10;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b10 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b10 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b10 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b10 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b10 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b10 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b10 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b10 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b10 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b10 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b10 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    // row 11
    v = t0 + a0 * b11;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t1 + a1 * b11 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t2 + a2 * b11 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t3 + a3 * b11 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t4 + a4 * b11 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t5 + a5 * b11 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t6 + a6 * b11 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t7 + a7 * b11 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t8 + a8 * b11 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t9 + a9 * b11 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t10 + a10 * b11 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t11 + a11 * b11 + c;
    t11 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t12 = v & S384_M32;
    t13 = v >> 32;
    q = (t0 * 3901742149) & S384_M32;
    v = t0 + q * 3435473267;
    c = v >> 32;
    v = t1 + q * 3974895978 + c;
    t0 = v & S384_M32;
    c = v >> 32;
    v = t2 + q * 1219536762 + c;
    t1 = v & S384_M32;
    c = v >> 32;
    v = t3 + q * 1478102450 + c;
    t2 = v & S384_M32;
    c = v >> 32;
    v = t4 + q * 4097256927 + c;
    t3 = v & S384_M32;
    c = v >> 32;
    v = t5 + q * 3345173889 + c;
    t4 = v & S384_M32;
    c = v >> 32;
    v = t6 + q * 4294967295 + c;
    t5 = v & S384_M32;
    c = v >> 32;
    v = t7 + q * 4294967295 + c;
    t6 = v & S384_M32;
    c = v >> 32;
    v = t8 + q * 4294967295 + c;
    t7 = v & S384_M32;
    c = v >> 32;
    v = t9 + q * 4294967295 + c;
    t8 = v & S384_M32;
    c = v >> 32;
    v = t10 + q * 4294967295 + c;
    t9 = v & S384_M32;
    c = v >> 32;
    v = t11 + q * 4294967295 + c;
    t10 = v & S384_M32;
    c = v >> 32;
    v = t12 + c;
    t11 = v & S384_M32;
    t12 = t13 + (v >> 32);
    let bw = 0;
    let r0 = wsub(wsub(t0, 3435473267), bw);
    bw = r0 >> 63;
    let r1 = wsub(wsub(t1, 3974895978), bw);
    bw = r1 >> 63;
    let r2 = wsub(wsub(t2, 1219536762), bw);
    bw = r2 >> 63;
    let r3 = wsub(wsub(t3, 1478102450), bw);
    bw = r3 >> 63;
    let r4 = wsub(wsub(t4, 4097256927), bw);
    bw = r4 >> 63;
    let r5 = wsub(wsub(t5, 3345173889), bw);
    bw = r5 >> 63;
    let r6 = wsub(wsub(t6, 4294967295), bw);
    bw = r6 >> 63;
    let r7 = wsub(wsub(t7, 4294967295), bw);
    bw = r7 >> 63;
    let r8 = wsub(wsub(t8, 4294967295), bw);
    bw = r8 >> 63;
    let r9 = wsub(wsub(t9, 4294967295), bw);
    bw = r9 >> 63;
    let r10 = wsub(wsub(t10, 4294967295), bw);
    bw = r10 >> 63;
    let r11 = wsub(wsub(t11, 4294967295), bw);
    bw = r11 >> 63;
    if t12 != 0 || bw == 0 {
        p384f[d * 12 + 0] = r0 & S384_M32;
        p384f[d * 12 + 1] = r1 & S384_M32;
        p384f[d * 12 + 2] = r2 & S384_M32;
        p384f[d * 12 + 3] = r3 & S384_M32;
        p384f[d * 12 + 4] = r4 & S384_M32;
        p384f[d * 12 + 5] = r5 & S384_M32;
        p384f[d * 12 + 6] = r6 & S384_M32;
        p384f[d * 12 + 7] = r7 & S384_M32;
        p384f[d * 12 + 8] = r8 & S384_M32;
        p384f[d * 12 + 9] = r9 & S384_M32;
        p384f[d * 12 + 10] = r10 & S384_M32;
        p384f[d * 12 + 11] = r11 & S384_M32;
        return 0;
    }
    p384f[d * 12 + 0] = t0;
    p384f[d * 12 + 1] = t1;
    p384f[d * 12 + 2] = t2;
    p384f[d * 12 + 3] = t3;
    p384f[d * 12 + 4] = t4;
    p384f[d * 12 + 5] = t5;
    p384f[d * 12 + 6] = t6;
    p384f[d * 12 + 7] = t7;
    p384f[d * 12 + 8] = t8;
    p384f[d * 12 + 9] = t9;
    p384f[d * 12 + 10] = t10;
    p384f[d * 12 + 11] = t11;
    return 0;
}

fn p384_consts() -> u64 {
    p384_set(P384_P, 0xffffffff, 0x0, 0x0, 0xffffffff, 0xfffffffe, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff);
    p384_set(P384_N, 0xccc52973, 0xecec196a, 0x48b0a77a, 0x581a0db2, 0xf4372ddf, 0xc7634d81, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff);
    p384_set(P384_ZERO, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_ONE, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_R2P, 0x1, 0xfffffffe, 0x0, 0x2, 0x0, 0xfffffffe, 0x0, 0x2, 0x1, 0x0, 0x0, 0x0);
    p384_set(P384_R2N, 0x19b409a9, 0x2d319b24, 0xdf1aa419, 0xff3d81e5, 0xfcb82947, 0xbc3e483a, 0x4aab1cc5, 0xd40d4917, 0x28266895, 0x3fb05b7a, 0x2b39bf21, 0xc84ee01);
    p384_set(P384_BM, 0x9d412dcc, 0x8118871, 0x7a4c32ec, 0xf729add8, 0x1920022e, 0x77f2209b, 0x94938ae2, 0xe3374bee, 0x1f022094, 0xb62b21f4, 0x604fbff9, 0xcd08114b);
    p384_set(P384_ONEM, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_NM2, 0xccc52971, 0xecec196a, 0x48b0a77a, 0x581a0db2, 0xf4372ddf, 0xc7634d81, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff);
    p384_set(P384_PMN, 0x333ad68c, 0x1313e696, 0xb74f5885, 0xa7e5f24c, 0xbc8d21f, 0x389cb27e, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_ONENM, 0x333ad68d, 0x1313e695, 0xb74f5885, 0xa7e5f24d, 0xbc8d220, 0x389cb27e, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 3, 0x49c0b528, 0x3dd07566, 0xa0d6ce38, 0x20e378e2, 0x541b4d6e, 0x879c3afc, 0x59a30eff, 0x64548684, 0x614ede2b, 0x812ff723, 0x299e1513, 0x4d3aadc2);
    p384_set(P384_GTAB + 4, 0x4b03a4fe, 0x23043dad, 0x7bb4a9ac, 0xa1bfa8bf, 0x2e83b050, 0x8bade756, 0x68f4ffd9, 0xc6c35219, 0x3969a840, 0xdd800226, 0x5a15c5e9, 0x2b78abc2);
    p384_set(P384_GTAB + 5, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 6, 0x783dde91, 0xc8229e55, 0x22b53f0, 0x8e6c8f2e, 0xff9d48a1, 0x3504e6f0, 0xf0687f50, 0xda821495, 0x2de4b506, 0x9c90a4fd, 0x427460c3, 0xdb93b776);
    p384_set(P384_GTAB + 7, 0x3140bfda, 0x42ea8463, 0xc2aaccd8, 0xe8e8e4a8, 0xdc588258, 0x15e4f18b, 0x5172bad9, 0x9f1fe41, 0xb0e684, 0x70d4309, 0x123df0c2, 0xe34947f7);
    p384_set(P384_GTAB + 8, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 9, 0xc1dc4073, 0x5e4dbe6, 0xf04f779c, 0xc54ea9ff, 0xa170ccf0, 0x6b2034e9, 0xd51c6c3e, 0x3a48d732, 0x263aa470, 0xe36f7e2d, 0xe7c1c3ac, 0xd283fe68);
    p384_set(P384_GTAB + 10, 0xc04ee157, 0x7e284821, 0x7ae0e36d, 0x92d789a7, 0x4ef67446, 0x132663c0, 0xd2e1d0b4, 0x68012d5a, 0x5102b339, 0xf6db68b1, 0x983292af, 0x465465fc);
    p384_set(P384_GTAB + 11, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 12, 0xebb68f2c, 0xaae8477, 0xee0421e3, 0x30594ccb, 0xaecac46, 0x2e4f153b, 0x736400ad, 0x78358d4, 0xd685d979, 0xfb40f647, 0x34179228, 0xcfeee6dd);
    p384_set(P384_GTAB + 13, 0x9b3a03b2, 0x54f3e8e7, 0x7bfec97e, 0xe74bb7f1, 0x4c542ad1, 0x8e3e61a3, 0x418c693, 0x147162d3, 0x3820017d, 0xe607b9e3, 0x303df319, 0x50946875);
    p384_set(P384_GTAB + 14, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 15, 0x68f1f0df, 0xbb595eba, 0xcc873466, 0xc185c0cb, 0x293c703b, 0x7f1eb1b5, 0xaacc05e6, 0x60db2cf5, 0xe2e8e4c6, 0xc676b987, 0x1d178ffb, 0xe1bb26b1);
    p384_set(P384_GTAB + 16, 0x7073fa21, 0x2b694ba0, 0x72f34566, 0x22c16e2e, 0x1c35b99, 0x80b61b31, 0x982c0411, 0x4b237faf, 0x24de236d, 0xe6c59440, 0xe209e4a3, 0x4db1c9d6);
    p384_set(P384_GTAB + 17, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 18, 0x7d56dad8, 0x7eb5c931, 0x39d3413a, 0xcb2454b3, 0x580d57f2, 0xec52930f, 0x1bdf6015, 0x2a33f666, 0x2b02d33b, 0x4f0f6a96, 0xf0430c40, 0xc482e189);
    p384_set(P384_GTAB + 19, 0xa7b08203, 0x3f62b16e, 0x5b3d4dce, 0x739ac69d, 0xb79e33b0, 0x8bd4bffc, 0x1b546f05, 0x93c9e5f6, 0xdf21559a, 0x586d8ede, 0xaf2a9eba, 0xc9962152);
    p384_set(P384_GTAB + 20, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 21, 0x7d69222b, 0xdf13b9d1, 0x874774b1, 0x4ce6415f, 0x211faa95, 0x731edcf8, 0x659753ed, 0x5f4215d1, 0x9db2df55, 0xf893db58, 0x1c89025b, 0x932c9f81);
    p384_set(P384_GTAB + 22, 0x7706a61e, 0x996b220, 0xa8641c79, 0x135349d5, 0x50130844, 0x65aad76f, 0x1fff780, 0xff37c04, 0x693b0706, 0xf57f238e, 0xaf6c9b3e, 0xd90a16b6);
    p384_set(P384_GTAB + 23, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 24, 0xdd9bcbba, 0x23f60a05, 0xae9b587a, 0x9e336de5, 0x93d7e30f, 0x1c5c2e71, 0x4f3ddb37, 0x1d9aebd6, 0x16b66423, 0x1c7b5fe1, 0x349cd9b1, 0x5db4f184);
    p384_set(P384_GTAB + 25, 0xe6655a44, 0xd2cfe83, 0xb7e55e87, 0x836dbb36, 0x7d8686e4, 0x701754bf, 0xa42dbba2, 0xe9923263, 0xc48ecf0e, 0x7008d943, 0xd27ef61, 0x3c0c6dd7);
    p384_set(P384_GTAB + 26, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 27, 0x2353b92f, 0x2f5d200e, 0x3fd7e4f9, 0xe35d8729, 0xa96d745d, 0x26094833, 0x3cbfff3f, 0xdc351dc1, 0xdad54d6a, 0x26d464c6, 0x53636c6a, 0x5cab1d1d);
    p384_set(P384_GTAB + 28, 0xb18ec0b0, 0xf2813072, 0xd742aa2f, 0x3777e270, 0x33ca7c2, 0x27f061c7, 0x68ead0d8, 0xa6ecaccc, 0xee69a754, 0x7d9429f4, 0x31e8f5c6, 0xe7706334);
    p384_set(P384_GTAB + 29, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 30, 0xc8d99c02, 0x845539d3, 0xe58d6787, 0x2a15a9a6, 0xab225fa3, 0xe9f6368e, 0xeb32cabe, 0x54a612d7, 0x5c4845ec, 0xc2f64602, 0xdb1c212e, 0xa91a5280);
    p384_set(P384_GTAB + 31, 0xe67b5fce, 0xbb971f78, 0x13b9e85c, 0x3a530eb, 0x794eabfd, 0x592ac0ba, 0xcfd7fd1d, 0x81961b8c, 0x47a9b8aa, 0x3e03370a, 0xc80174e8, 0x6eb995be);
    p384_set(P384_GTAB + 32, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 33, 0xb68b8c7d, 0xc7708b19, 0x44377aba, 0x4532077c, 0x6cdad64f, 0xdcc6770, 0x147b6602, 0x1b8bf56, 0xf0561d79, 0xf8d89885, 0x7ba9c437, 0x9c19e9fc);
    p384_set(P384_GTAB + 34, 0xbdc4ba25, 0x764eb146, 0xac144b83, 0x604fe46b, 0x8a77e780, 0x3ce81329, 0xfe9e682e, 0x2e070f36, 0x3a53287a, 0x41821d0c, 0x3533f918, 0x9aa62f9f);
    p384_set(P384_GTAB + 35, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 36, 0x70313de0, 0x3db84772, 0x5d970420, 0xd4258cc5, 0xc8edfee1, 0x3aced26, 0x35d77d83, 0xf67eb422, 0xcf9ab45c, 0x523c40db, 0x9c35b26d, 0x627b415f);
    p384_set(P384_GTAB + 37, 0x8be55ed8, 0xfacc45e4, 0x27aa651a, 0x80d60af6, 0xd0e102ac, 0x8c79848f, 0x66bed5af, 0x40c64a4e, 0xf7942f0e, 0x329eab1, 0xf9c4af3d, 0xc6e430e);
    p384_set(P384_GTAB + 38, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 39, 0x75ccbdfb, 0x9b7aeb7e, 0xf6749a95, 0xb25e28c5, 0x33b7d4ae, 0x8a7a8e46, 0xd9c1bd56, 0xdb5203a8, 0xed22df97, 0xd2657265, 0x8cf23c94, 0xb51c56e1);
    p384_set(P384_GTAB + 40, 0x6c3d812d, 0xf4d39459, 0x87cae0c2, 0xd8e88f1a, 0xcf4d0fe3, 0x789a2a48, 0xfec38d60, 0xb7feac2d, 0x3b490ec3, 0x81fdbd1c, 0xcc6979e1, 0x4617adb7);
    p384_set(P384_GTAB + 41, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 42, 0x8f75244c, 0x5865e501, 0x1ec909f, 0xd02225fb, 0xb1f85c2a, 0xca6b1af8, 0x88957166, 0x44ce05ff, 0x5710c0c9, 0x8058994c, 0x32f6b1ba, 0x46d227c4);
    p384_set(P384_GTAB + 43, 0x3cb68e5, 0xbe4b4a90, 0x730a99d1, 0x540b8b82, 0xe11dbbbf, 0x1ecc8585, 0xd9c3b691, 0x72445345, 0x13690a74, 0x647d24db, 0xdefbadf5, 0x4429839d);
    p384_set(P384_GTAB + 44, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    p384_set(P384_GTAB + 45, 0x4709f4a9, 0x446ad888, 0xec3dabd8, 0x2b7210e2, 0x50e07b34, 0x83ccf195, 0x789b3075, 0x59500917, 0xeb085993, 0xfc01fd4, 0x4903026b, 0xfb62d26f);
    p384_set(P384_GTAB + 46, 0x6fe989bb, 0x2309cc9d, 0x144bd586, 0x61609cbd, 0xde06610c, 0x4b23d3a0, 0xd898f470, 0xdddc2866, 0x400c5797, 0x8733fc41, 0xd0bc2716, 0x5a68c6fe);
    p384_set(P384_GTAB + 47, 0x1, 0xffffffff, 0xffffffff, 0x0, 0x1, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0, 0x0);
    return 0;
}

fn s384_consts() -> u64 {
    s384k[0] = 0x428a2f98d728ae22;
    s384k[1] = 0x7137449123ef65cd;
    s384k[2] = 0xb5c0fbcfec4d3b2f;
    s384k[3] = 0xe9b5dba58189dbbc;
    s384k[4] = 0x3956c25bf348b538;
    s384k[5] = 0x59f111f1b605d019;
    s384k[6] = 0x923f82a4af194f9b;
    s384k[7] = 0xab1c5ed5da6d8118;
    s384k[8] = 0xd807aa98a3030242;
    s384k[9] = 0x12835b0145706fbe;
    s384k[10] = 0x243185be4ee4b28c;
    s384k[11] = 0x550c7dc3d5ffb4e2;
    s384k[12] = 0x72be5d74f27b896f;
    s384k[13] = 0x80deb1fe3b1696b1;
    s384k[14] = 0x9bdc06a725c71235;
    s384k[15] = 0xc19bf174cf692694;
    s384k[16] = 0xe49b69c19ef14ad2;
    s384k[17] = 0xefbe4786384f25e3;
    s384k[18] = 0x0fc19dc68b8cd5b5;
    s384k[19] = 0x240ca1cc77ac9c65;
    s384k[20] = 0x2de92c6f592b0275;
    s384k[21] = 0x4a7484aa6ea6e483;
    s384k[22] = 0x5cb0a9dcbd41fbd4;
    s384k[23] = 0x76f988da831153b5;
    s384k[24] = 0x983e5152ee66dfab;
    s384k[25] = 0xa831c66d2db43210;
    s384k[26] = 0xb00327c898fb213f;
    s384k[27] = 0xbf597fc7beef0ee4;
    s384k[28] = 0xc6e00bf33da88fc2;
    s384k[29] = 0xd5a79147930aa725;
    s384k[30] = 0x06ca6351e003826f;
    s384k[31] = 0x142929670a0e6e70;
    s384k[32] = 0x27b70a8546d22ffc;
    s384k[33] = 0x2e1b21385c26c926;
    s384k[34] = 0x4d2c6dfc5ac42aed;
    s384k[35] = 0x53380d139d95b3df;
    s384k[36] = 0x650a73548baf63de;
    s384k[37] = 0x766a0abb3c77b2a8;
    s384k[38] = 0x81c2c92e47edaee6;
    s384k[39] = 0x92722c851482353b;
    s384k[40] = 0xa2bfe8a14cf10364;
    s384k[41] = 0xa81a664bbc423001;
    s384k[42] = 0xc24b8b70d0f89791;
    s384k[43] = 0xc76c51a30654be30;
    s384k[44] = 0xd192e819d6ef5218;
    s384k[45] = 0xd69906245565a910;
    s384k[46] = 0xf40e35855771202a;
    s384k[47] = 0x106aa07032bbd1b8;
    s384k[48] = 0x19a4c116b8d2d0c8;
    s384k[49] = 0x1e376c085141ab53;
    s384k[50] = 0x2748774cdf8eeb99;
    s384k[51] = 0x34b0bcb5e19b48a8;
    s384k[52] = 0x391c0cb3c5c95a63;
    s384k[53] = 0x4ed8aa4ae3418acb;
    s384k[54] = 0x5b9cca4f7763e373;
    s384k[55] = 0x682e6ff3d6b2b8a3;
    s384k[56] = 0x748f82ee5defb2fc;
    s384k[57] = 0x78a5636f43172f60;
    s384k[58] = 0x84c87814a1f0ab72;
    s384k[59] = 0x8cc702081a6439ec;
    s384k[60] = 0x90befffa23631e28;
    s384k[61] = 0xa4506cebde82bde9;
    s384k[62] = 0xbef9a3f7b2c67915;
    s384k[63] = 0xc67178f2e372532b;
    s384k[64] = 0xca273eceea26619c;
    s384k[65] = 0xd186b8c721c0c207;
    s384k[66] = 0xeada7dd6cde0eb1e;
    s384k[67] = 0xf57d4f7fee6ed178;
    s384k[68] = 0x06f067aa72176fba;
    s384k[69] = 0x0a637dc5a2c898a6;
    s384k[70] = 0x113f9804bef90dae;
    s384k[71] = 0x1b710b35131c471b;
    s384k[72] = 0x28db77f523047d84;
    s384k[73] = 0x32caab7b40c72493;
    s384k[74] = 0x3c9ebe0a15c9bebc;
    s384k[75] = 0x431d67c49c100d4c;
    s384k[76] = 0x4cc5d4becb3e42b6;
    s384k[77] = 0x597f299cfc657e2a;
    s384k[78] = 0x5fcb6fab3ad6faec;
    s384k[79] = 0x6c44198c4a475817;
    s384_ready = 1;
    return 0;
}

fn s384_iv() -> u64 {
    s384h[0] = 0xcbbb9d5dc1059ed8;
    s384h[1] = 0x629a292a367cd507;
    s384h[2] = 0x9159015a3070dd17;
    s384h[3] = 0x152fecd8f70e5939;
    s384h[4] = 0x67332667ffc00b31;
    s384h[5] = 0x8eb44a8768581511;
    s384h[6] = 0xdb0c2e0d64f98fa7;
    s384h[7] = 0x47b5481dbefa4fa4;
    return 0;
}

// END GENERATED

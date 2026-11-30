// X25519 (RFC 7748) in tl0: the ephemeral key exchange of commonware-
// stream's handshake (commonware-cryptography handshake::sake uses
// x25519-dalek; it rejects an all-zero shared secret as non-contributory).
//
// Build: crypto/x25519.tl YOURS.tl (needs nothing else).
// API (arena addresses; scalar and result secret):
//   x25519(out, scalar, u)    out[0..32] = X25519(scalar, u): scalar clamped,
//                             u's top bit masked, non-canonical u accepted
//                             (reduced mod p) as RFC 7748 asks. Returns 1
//                             when the result is all zero (a low-order u:
//                             reject it, as commonware does), else 0; the
//                             zero check is constant time.
//   x25519_base(out, scalar)  the same with u = 9 (the public key).
//
// Field 2^255 - 19 in ten limbs of 26 and 25 bits (radix 2^25.5, as ref10)
// held unsigned in u64: tl0 has no 64x64 high multiply, and these limbs keep
// every product sum below 2^61. Elements live in x2_f in slots of ten
// limbs; the ct_ field ops take public slot numbers. After every op each
// limb is below 2^26 (limb 1 below 2^25 + 2^14), which the bounds rely on:
// a mul's column sums are at most 10 * 2 * 2^52.1 < 2^57, folded with *19
// below 2^61, and sub adds 4p limb-wise so it never goes negative.
// The ladder is the RFC's: 255 steps, one constant-time conditional swap
// per step (mask from the scalar bit), inversion by Fermat's fixed chain.
// Every ct_ function passes ctlint.

const X2_M26 = 67108863;
const X2_M25 = 33554431;
const X2_NSLOT = 24;

// slots: 0 x1, 1 x2, 2 z2, 3 x3, 4 z3, 5 a, 6 aa, 7 b, 8 bb, 9 e, 10 c,
// 11 d, 12 da, 13 cb, 14 t, 15..21 inversion temporaries, 22 out
var x2_f: [u64; 240];
var x2_t: [u64; 20];
var x2_k: [u8; 32];
var x2_o: [u8; 32];

// Limb i's width: 26 for even i, 25 for odd.
// ct-public: i
@total fn ct_x2_w(i: u64) -> u64 {
    return 26 - (i & 1);
}

// Carry slot d's limbs (each below 2^63) into range.
// ct-public: d
@trusted("limb carry: limbs below 2^26 after every op keep each sum below 2^61 (header), which intervals cannot carry through x2_f")
fn ct_x2_carry(d: u64) -> u64 {
    let b = d * 10;
    let i = 0;
    while i < 9 fuel 9 {
        let w = ct_x2_w(i);
        let v = x2_f[b + i];
        x2_f[b + i] = v & ((1 << w) - 1);
        x2_f[b + i + 1] = x2_f[b + i + 1] + (v >> w);
        i = i + 1;
    }
    let top = x2_f[b + 9];
    x2_f[b + 9] = top & X2_M25;
    let l0 = x2_f[b] + 19 * (top >> 25);
    x2_f[b] = l0 & X2_M26;
    x2_f[b + 1] = x2_f[b + 1] + (l0 >> 26);
    return 0;
}

// ct-public: d a b
@trusted("limb add: limbs below 2^26 after every op keep each sum below 2^61 (header), which intervals cannot carry through x2_f")
fn ct_x2_add(d: u64, a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 10 fuel 10 {
        x2_f[d * 10 + i] = x2_f[a * 10 + i] + x2_f[b * 10 + i];
        i = i + 1;
    }
    return ct_x2_carry(d);
}

// d = a + 4p - b (4p limb-wise: 4 * (2^26 - 19), 4 * (2^25 - 1), ...).
// ct-public: d a b
@trusted("limb sub: limbs below 2^26 after every op keep each sum below 2^61 (header), which intervals cannot carry through x2_f")
fn ct_x2_sub(d: u64, a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 10 fuel 10 {
        let p4 = 4 * ((1 << ct_x2_w(i)) - 1) - 72 * (1 - ((i + 15) >> 4));
        x2_f[d * 10 + i] = x2_f[a * 10 + i] + p4 - x2_f[b * 10 + i];
        i = i + 1;
    }
    return ct_x2_carry(d);
}

// d = a * b (d may be a or b).
// ct-public: d a b
@trusted("limb mul: limbs below 2^26 after every op keep each sum below 2^61 (header), which intervals cannot carry through x2_f")
fn ct_x2_mul(d: u64, a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 19 fuel 19 {
        x2_t[i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < 10 fuel 10 {
        let aj = x2_f[a * 10 + j];
        let aj2 = aj * 2;
        let k = 0;
        while k < 10 fuel 10 {
            // odd times odd limbs carry an extra factor 2 (radix 2^25.5)
            let odd = j & k & 1;
            let m = (aj & wsub(odd, 1)) | (aj2 & wsub(0, odd));
            x2_t[j + k] = x2_t[j + k] + m * x2_f[b * 10 + k];
            k = k + 1;
        }
        j = j + 1;
    }
    let q = 0;
    while q < 9 fuel 9 {
        x2_t[q] = x2_t[q] + 19 * x2_t[q + 10];
        q = q + 1;
    }
    let r = 0;
    while r < 10 fuel 10 {
        x2_f[d * 10 + r] = x2_t[r];
        r = r + 1;
    }
    return ct_x2_carry(d);
}

// d = a * 121665 (a24 = (486662 - 2) / 4).
// ct-public: d a
@trusted("limb mul by 121665: limbs below 2^26 after every op keep each sum below 2^61 (header), which intervals cannot carry through x2_f")
fn ct_x2_mul_a24(d: u64, a: u64) -> u64 {
    let i = 0;
    while i < 10 fuel 10 {
        x2_f[d * 10 + i] = x2_f[a * 10 + i] * 121665;
        i = i + 1;
    }
    return ct_x2_carry(d);
}

// d = a^(2^n) (n >= 1).
// ct-public: d a n
@pre(d < X2_NSLOT && a < X2_NSLOT && n <= 255)
fn ct_x2_sqn(d: u64, a: u64, n: u64) -> u64 {
    ct_x2_mul(d, a, a);
    let i = 1;
    while i < n fuel 255 {
        ct_x2_mul(d, d, d);
        i = i + 1;
    }
    return 0;
}

// ct-public: d a
@pre(d < X2_NSLOT && a < X2_NSLOT)
fn ct_x2_copy(d: u64, a: u64) -> u64 {
    let i = 0;
    while i < 10 fuel 10 {
        x2_f[d * 10 + i] = x2_f[a * 10 + i];
        i = i + 1;
    }
    return 0;
}

// d = a^(p - 2) = 1/a (0 for a = 0), the ref10 chain: 254 squarings, 11
// multiplications. Uses slots 15..21.
// ct-public: d a
@pre(d < X2_NSLOT && a < X2_NSLOT)
fn ct_x2_inv(d: u64, a: u64) -> u64 {
    ct_x2_sqn(15, a, 1);
    ct_x2_sqn(16, 15, 2);
    ct_x2_mul(16, 16, a);
    ct_x2_mul(15, 16, 15);
    ct_x2_sqn(17, 15, 1);
    ct_x2_mul(16, 17, 16);
    ct_x2_sqn(17, 16, 5);
    ct_x2_mul(16, 17, 16);
    ct_x2_sqn(17, 16, 10);
    ct_x2_mul(17, 17, 16);
    ct_x2_sqn(18, 17, 20);
    ct_x2_mul(17, 18, 17);
    ct_x2_sqn(17, 17, 10);
    ct_x2_mul(16, 17, 16);
    ct_x2_sqn(17, 16, 50);
    ct_x2_mul(17, 17, 16);
    ct_x2_sqn(18, 17, 100);
    ct_x2_mul(17, 18, 17);
    ct_x2_sqn(17, 17, 50);
    ct_x2_mul(16, 17, 16);
    ct_x2_sqn(16, 16, 5);
    ct_x2_mul(d, 16, 15);
    return 0;
}

// Swap slots a and b when bit is 1, in constant time.
// ct-public: a b
@pre(a < X2_NSLOT && b < X2_NSLOT)
fn ct_x2_cswap(bit: u64, a: u64, b: u64) -> u64 {
    let m = wsub(0, bit);
    let i = 0;
    while i < 10 fuel 10 {
        let x = x2_f[a * 10 + i];
        let y = x2_f[b * 10 + i];
        let t = m & (x ^ y);
        x2_f[a * 10 + i] = x ^ t;
        x2_f[b * 10 + i] = y ^ t;
        i = i + 1;
    }
    return 0;
}

// Little-endian 64-bit word from the 8 bytes at a.
// ct-public: a
@span(a, 8)
fn ct_x2_le64(a: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = v | (load8(a + i) << (8 * i));
        i = i + 1;
    }
    return v;
}

// Slot d from the 32 bytes at a, bit 255 ignored.
// ct-public: d a
@pre(d < X2_NSLOT)
@span(a, 32)
fn ct_x2_frombytes(d: u64, a: u64) -> u64 {
    let w0 = ct_x2_le64(a);
    let w1 = ct_x2_le64(a + 8);
    let w2 = ct_x2_le64(a + 16);
    let w3 = ct_x2_le64(a + 24);
    let b = d * 10;
    x2_f[b] = w0 & X2_M26;
    x2_f[b + 1] = (w0 >> 26) & X2_M25;
    x2_f[b + 2] = ((w0 >> 51) | ((w1 & 8191) << 13)) & X2_M26;
    x2_f[b + 3] = (w1 >> 13) & X2_M25;
    x2_f[b + 4] = (w1 >> 38) & X2_M26;
    x2_f[b + 5] = w2 & X2_M25;
    x2_f[b + 6] = (w2 >> 25) & X2_M26;
    x2_f[b + 7] = ((w2 >> 51) | ((w3 & 4095) << 13)) & X2_M25;
    x2_f[b + 8] = (w3 >> 12) & X2_M26;
    x2_f[b + 9] = (w3 >> 38) & X2_M25;
    return 0;
}

// Slot d fully reduced (canonical, below p) and stored as 32 bytes at out.
// ct-public: d out
@trusted("limb carry and freeze; out is the caller's 32 bytes: limbs below 2^26 after every op keep each sum below 2^61 (header), which intervals cannot carry through x2_f")
fn ct_x2_tobytes(out: u64, d: u64) -> u64 {
    ct_x2_carry(d);
    ct_x2_carry(d);
    ct_x2_carry(d);
    let b = d * 10;
    // now value < 2^255; q = 1 iff value + 19 >= 2^255 iff value >= p
    let c = (x2_f[b] + 19) >> 26;
    let i = 1;
    while i < 10 fuel 9 {
        c = (x2_f[b + i] + c) >> ct_x2_w(i);
        i = i + 1;
    }
    x2_f[b] = x2_f[b] + 19 * c;
    let j = 0;
    while j < 9 fuel 9 {
        let w = ct_x2_w(j);
        let v = x2_f[b + j];
        x2_f[b + j] = v & ((1 << w) - 1);
        x2_f[b + j + 1] = x2_f[b + j + 1] + (v >> w);
        j = j + 1;
    }
    x2_f[b + 9] = x2_f[b + 9] & X2_M25;
    let w0 = x2_f[b] | (x2_f[b + 1] << 26) | (x2_f[b + 2] << 51);
    let w1 = (x2_f[b + 2] >> 13) | (x2_f[b + 3] << 13) | (x2_f[b + 4] << 38);
    let w2 = x2_f[b + 5] | (x2_f[b + 6] << 25) | (x2_f[b + 7] << 51);
    let w3 = (x2_f[b + 7] >> 13) | (x2_f[b + 8] << 12) | (x2_f[b + 9] << 38);
    let k = 0;
    while k < 8 fuel 8 {
        store8(out + k, (w0 >> (8 * k)) & 255);
        store8(out + 8 + k, (w1 >> (8 * k)) & 255);
        store8(out + 16 + k, (w2 >> (8 * k)) & 255);
        store8(out + 24 + k, (w3 >> (8 * k)) & 255);
        k = k + 1;
    }
    return 0;
}

// x2_k = the clamped scalar from the 32 bytes at s.
// ct-public: s
@span(s, 32)
fn ct_x2_clamp(s: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        x2_k[i] = load8(s + i);
        i = i + 1;
    }
    x2_k[0] = x2_k[0] & 248;
    x2_k[31] = (x2_k[31] & 127) | 64;
    return 0;
}

// The Montgomery ladder on x2_k and slot 0 (u); x2/z2 left in slots 1, 2.
fn ct_x2_ladder() -> u64 {
    let i = 0;
    while i < 10 fuel 10 {
        x2_f[10 + i] = 0;
        x2_f[20 + i] = 0;
        x2_f[30 + i] = x2_f[i];
        x2_f[40 + i] = 0;
        i = i + 1;
    }
    x2_f[10] = 1;
    x2_f[40] = 1;
    let swap = 0;
    let s = 0;
    while s < 255 fuel 255 {
        let t = 254 - s;
        let kt = (x2_k[t >> 3] >> (t & 7)) & 1;
        swap = swap ^ kt;
        ct_x2_cswap(swap, 1, 3);
        ct_x2_cswap(swap, 2, 4);
        swap = kt;
        ct_x2_add(5, 1, 2);
        ct_x2_mul(6, 5, 5);
        ct_x2_sub(7, 1, 2);
        ct_x2_mul(8, 7, 7);
        ct_x2_sub(9, 6, 8);
        ct_x2_add(10, 3, 4);
        ct_x2_sub(11, 3, 4);
        ct_x2_mul(12, 11, 5);
        ct_x2_mul(13, 10, 7);
        ct_x2_add(14, 12, 13);
        ct_x2_mul(3, 14, 14);
        ct_x2_sub(14, 12, 13);
        ct_x2_mul(14, 14, 14);
        ct_x2_mul(4, 0, 14);
        ct_x2_mul(1, 6, 8);
        ct_x2_mul_a24(14, 9);
        ct_x2_add(14, 6, 14);
        ct_x2_mul(2, 9, 14);
        s = s + 1;
    }
    ct_x2_cswap(swap, 1, 3);
    ct_x2_cswap(swap, 2, 4);
    return 0;
}

// x2 / z2 into the 32 bytes at out; returns 1 when they are all zero.
// ct-public: out
@span(out, 32)
fn ct_x2_finish(out: u64) -> u64 {
    ct_x2_inv(22, 2);
    ct_x2_mul(22, 22, 1);
    ct_x2_tobytes(out, 22);
    let acc = 0;
    let i = 0;
    while i < 32 fuel 32 {
        acc = acc | load8(out + i);
        i = i + 1;
    }
    // ct-declassify: whether the shared secret is all zero (a low-order
    // point, which the caller rejects in public)
    return wsub(acc, 1) >> 63;
}

// ct-secret: scalar
// ct-entry
// ct-public: out scalar u
@span(out, 32, scalar, 32, u, 32)
fn x25519(out: u64, scalar: u64, u: u64) -> u64 {
    ct_x2_clamp(scalar);
    ct_x2_frombytes(0, u);
    ct_x2_ladder();
    return ct_x2_finish(out);
}

// ct-public-out: out
// ct-secret: scalar
// ct-entry
// ct-public: out scalar
@span(out, 32, scalar, 32)
@total
fn x25519_base(out: u64, scalar: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        x2_o[i] = 0;
        i = i + 1;
    }
    x2_o[0] = 9;
    return x25519(out, scalar, bufaddr(x2_o));
}

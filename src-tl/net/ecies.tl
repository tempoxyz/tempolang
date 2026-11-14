// secp256k1 ECDH and devp2p's ECIES (rlpx.md "ECIES Encryption"): the
// shared secret is the x coordinate of k * P, keys come from NIST SP 800-56
// concatenation KDF over SHA-256 (kE || kM = SHA256(00000001 || S)), the
// cipher is AES-128-CTR under kE with a random IV, and the tag is
// HMAC-SHA256(SHA256(kM), iv || c || s2), s2 the EIP-8 size prefix.
//
// Build: crypto/sha256.tl crypto/hmac_sha256.tl crypto/aes.tl
// crypto/aes_ctr.tl crypto/secp256k1.tl net/ecies.tl (+ rt.tl).
// API (arena addresses; points are 64 bytes X || Y, scalars 32 bytes, all
// big-endian):
//   ei_mul(k, p, out64) -> 1 | 0      out = k * P (P = G when p is 0); 0 when
//                                     k is not in [1, n-1], P is not on the
//                                     curve or the result is infinity
//   ei_pub(k, out64) -> 1 | 0         k * G
//   ei_ecdh(k, p, out32) -> 1 | 0     x of k * P
//   ei_encrypt(p, msg, n, s2, s2n, rnd, out) -> length (n + EI_OVER) | 0
//       rnd: 48 bytes, the ephemeral scalar r then the IV; out = 04 || R ||
//       iv || c || tag
//   ei_decrypt(k, in, n, s2, s2n, out) -> plaintext length | U64_ALL
// The point multiplication is secp256k1.tl's u1 G + u2 R (k6_shamir, GLV
// and wNAF) on public-looking control flow, not a constant-time ladder:
// fine for the ephemeral and test keys an RLPx client uses, not for a
// long-lived key on a shared host.

const EI_OVER = 113;

var ei_z: [u8; 32];
var ei_xy: [u8; 64];
var ei_k: [u8; 64];
var ei_mk: [u8; 32];
var ei_tag: [u8; 32];

// skf slot d = the 32 big-endian bytes at a.
fn ei_ld(d: u64, a: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        let o = a + 28 - 4 * k;
        skf[d * 8 + k] = (load8(o) << 24) | (load8(o + 1) << 16) | (load8(o + 2) << 8) | load8(o + 3);
        k = k + 1;
    }
    return 0;
}

// skf slot s -> 32 big-endian bytes at a.
fn ei_st(s: u64, a: u64) -> u64 {
    let k = 0;
    while k < 8 fuel 8 {
        let o = a + 28 - 4 * k;
        let x = skf[s * 8 + k];
        store8(o, (x >> 24) & 255);
        store8(o + 1, (x >> 16) & 255);
        store8(o + 2, (x >> 8) & 255);
        store8(o + 3, x & 255);
        k = k + 1;
    }
    return 0;
}

fn ei_mul(k: u64, p: u64, out: u64) -> u64 {
    sk_init();
    ei_ld(EC_Z, k);
    if ct_sk_iszero(EC_Z) == 1 || ct_sk_lt(EC_Z, SK_N) == 0 {
        return 0;
    }
    if p == 0 {
        ct_sk_copy(EC_R, SK_GX);
        ct_sk_copy(EC_S, SK_GY);
    } else {
        ei_ld(EC_R, p);
        ei_ld(EC_S, p + 32);
        if ct_sk_lt(EC_R, SK_P) == 0 || ct_sk_lt(EC_S, SK_P) == 0 {
            return 0;
        }
    }
    let rx = K6_V;
    let rhs = K6_V + 1;
    let y = K6_V + 2;
    let y2 = K6_V + 3;
    ct_k6_from32(rx, EC_R);
    ct_k6_from32(y, EC_S);
    k6_vsqn(rhs, rx, 1);
    k6_vmul(rhs, rhs, rx);
    ct_k6_add(rhs, rhs, K6_B7);
    k6_vsqn(y2, y, 1);
    if k6_eq(y2, rhs) == 0 {
        return 0;
    }
    ct_k6_copy(K6_RP, rx);
    ct_k6_copy(K6_RP + 1, y);
    ct_k6_copy(K6_RP + 2, K6_ONE);
    if k6_shamir(SK_ZERO, EC_Z) == 1 {
        return 0;
    }
    let zi = K6_V + 4;
    let zi2 = K6_V + 5;
    let t = K6_V + 6;
    k6_vinv(zi, K6_ACC + 2);
    k6_vsqn(zi2, zi, 1);
    k6_vmul(t, K6_ACC, zi2);
    ct_k6_to32(EC_QX, t);
    k6_vmul(zi2, zi2, zi);
    k6_vmul(t, K6_ACC + 1, zi2);
    ct_k6_to32(EC_QY, t);
    ei_st(EC_QX, out);
    ei_st(EC_QY, out + 32);
    return 1;
}

fn ei_pub(k: u64, out: u64) -> u64 {
    return ei_mul(k, 0, out);
}

fn ei_ecdh(k: u64, p: u64, out: u64) -> u64 {
    let xy = bufaddr(ei_xy);
    if ei_mul(k, p, xy) == 0 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        store8(out + i, load8(xy + i));
        i = i + 1;
    }
    return 1;
}

// ei_k[0..16] = kE, ei_k[16..32] = kM, ei_mk = SHA256(kM) from ei_z.
fn ei_kdf() -> u64 {
    let b = bufaddr(ei_xy);
    store8(b, 0);
    store8(b + 1, 0);
    store8(b + 2, 0);
    store8(b + 3, 1);
    let i = 0;
    while i < 32 fuel 32 {
        store8(b + 4 + i, ei_z[i]);
        i = i + 1;
    }
    sha256_to(b, 36, bufaddr(ei_k));
    sha256_to(bufaddr(ei_k) + 16, 16, bufaddr(ei_mk));
    return 0;
}

// ei_tag = HMAC-SHA256(ei_mk, iv || c || s2) over the n bytes at ivc.
fn ei_mac(ivc: u64, n: u64, s2: u64, s2n: u64) -> u64 {
    hm_begin(bufaddr(ei_mk), 32);
    hm_update(ivc, n);
    if s2n > 0 {
        hm_update(s2, s2n);
    }
    hm_end(bufaddr(ei_tag));
    return 0;
}

fn ei_encrypt(p: u64, msg: u64, n: u64, s2: u64, s2n: u64, rnd: u64, out: u64) -> u64 {
    store8(out, 4);
    if ei_pub(rnd, out + 1) == 0 {
        return 0;
    }
    if ei_ecdh(rnd, p, bufaddr(ei_z)) == 0 {
        return 0;
    }
    ei_kdf();
    let i = 0;
    while i < 16 fuel 16 {
        store8(out + 65 + i, load8(rnd + 32 + i));
        i = i + 1;
    }
    i = 0;
    while i < n fuel 1099511627776 {
        store8(out + 81 + i, load8(msg + i));
        i = i + 1;
    }
    let cx = ax_new(bufaddr(ei_k), 16, rnd + 32);
    ax_ctr(cx, out + 81, n);
    ei_mac(out + 65, 16 + n, s2, s2n);
    i = 0;
    while i < 32 fuel 32 {
        store8(out + 81 + n + i, ei_tag[i]);
        i = i + 1;
    }
    return n + EI_OVER;
}

fn ei_decrypt(k: u64, in: u64, n: u64, s2: u64, s2n: u64, out: u64) -> u64 {
    if n < EI_OVER || load8(in) != 4 {
        return U64_ALL;
    }
    if ei_ecdh(k, in + 1, bufaddr(ei_z)) == 0 {
        return U64_ALL;
    }
    ei_kdf();
    let m = n - EI_OVER;
    ei_mac(in + 65, 16 + m, s2, s2n);
    let d = 0;
    let i = 0;
    while i < 32 fuel 32 {
        d = d | (ei_tag[i] ^ load8(in + 81 + m + i));
        i = i + 1;
    }
    if d != 0 {
        return U64_ALL;
    }
    i = 0;
    while i < m fuel 1099511627776 {
        store8(out + i, load8(in + 81 + i));
        i = i + 1;
    }
    let cx = ax_new(bufaddr(ei_k), 16, in + 65);
    ax_ctr(cx, out, m);
    return m;
}

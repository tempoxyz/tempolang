// secp256k1 ECDH and devp2p's ECIES (rlpx.md "ECIES Encryption"): the
// shared secret is the x coordinate of k * P, keys come from NIST SP 800-56
// concatenation KDF over SHA-256 (kE || kM = SHA256(00000001 || S)), the
// cipher is AES-128-CTR under kE with a random IV, and the tag is
// HMAC-SHA256(SHA256(kM), iv || c || s2), s2 the EIP-8 size prefix.
//
// Build: crypto/sha256.tl crypto/hmac_sha256.tl crypto/aes.tl
// crypto/aes_ctr.tl crypto/secp256k1.tl crypto/secp256k1_ecdh.tl
// net/ecies.tl (+ rt.tl).
// API (arena addresses; points are 64 bytes X || Y, scalars 32 bytes, all
// big-endian):
//   ei_mul(k, p, out64) -> 1 | 0      out = k * P (P = G when p is 0); 0 when
//                                     k is not in [1, n-1] or P is not on
//                                     the curve
//   ei_pub(k, out64) -> 1 | 0         k * G
//   ei_ecdh(k, p, out32) -> 1 | 0     x of k * P
//   ei_encrypt(p, msg, n, s2, s2n, rnd, out) -> length (n + EI_OVER) | 0
//       rnd: 48 bytes, the ephemeral scalar r then the IV; out = 04 || R ||
//       iv || c || tag
//   ei_decrypt(k, in, n, s2, s2n, out) -> plaintext length | U64_ALL
// The point multiplication is crypto/secp256k1_ecdh.tl's constant-time
// Montgomery ladder (complete projective formulas, masked swaps), so a
// long-lived node key (the validator's enode key) is safe on a shared
// host. The rest of ECIES is SHA-256, HMAC and fixsliced AES over public
// lengths, and the tag compare is masked.

const EI_OVER = 113;

var ei_z: [u8; 32];
var ei_xy: [u8; 64];
var ei_k: [u8; 64];
var ei_mk: [u8; 32];
var ei_tag: [u8; 32];
var ei_cx: u64;              // the one AES-CTR context ECIES reuses

fn ei_ctx(iv: u64) -> u64 {
    if ei_cx == 0 {
        ei_cx = ax_new(bufaddr(ei_k), 16, iv);
        return ei_cx;
    }
    return ax_init(ei_cx, bufaddr(ei_k), 16, iv);
}

fn ei_mul(k: u64, p: u64, out: u64) -> u64 {
    return ecdh_mul(k, p, out);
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
    let cx = ei_ctx(rnd + 32);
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
    let cx = ei_ctx(in + 65);
    ax_ctr(cx, out, m);
    return m;
}
@legacy;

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
// The old copy loops' fuel: a longer message trapped.
const EI_MAX = 1099511627776;

var ei_z: [u8; 32];
var ei_xy: [u8; 64];
var ei_k: [u8; 64];
var ei_mk: [u8; 32];
var ei_km: [u8; 16];            // kM, ei_kdf's SHA-256 input
var ei_tag: [u8; 32];
var ei_cx: [u8; 1056];       // the one AES-CTR context ECIES reuses (AX_SIZE bytes)

// --- crypto calls (crypto/*.tl is not checked) -------------------------------

// The AES-128-CTR context under ei_k, in ei_cx (AX_SIZE = 1056 bytes).
@span0(iv, 16) fn ei_ctx(iv: u64) -> u64 {
    return ax_init(bufaddr(ei_cx), bufaddr(ei_k), 16, iv);
}

@trusted("call into crypto/aes_ctr.tl: CTR keystream over n caller bytes") fn ei_ctr(cx: u64, a: u64, n: u64) -> u64 {
    return ax_ctr(cx, a, n);
}

@trusted("call into crypto/secp256k1_ecdh.tl: the constant-time ladder") fn ei_mul(k: u64, p: u64, out: u64) -> u64 {
    return ecdh_mul(k, p, out);
}

// ei_tag = HMAC-SHA256(ei_mk, iv || c || s2) over the n bytes at ivc.
@total @span(ivc, n, s2, s2n) fn ei_mac(ivc: u64, n: u64, s2: u64, s2n: u64) -> u64 {
    hm_begin(bufaddr(ei_mk), 32);
    hm_update(ivc, n);
    if s2n > 0 {
        hm_update(s2, s2n);
    }
    hm_end(bufaddr(ei_tag));
    return 0;
}

fn ei_pub(k: u64, out: u64) -> u64 {
    // ct-declassify: k G is the public key
    return ei_mul(k, 0, out);
}

@span(out, 32) fn ei_ecdh(k: u64, p: u64, out: u64) -> u64 {
    let xy = bufaddr(ei_xy);
    if ei_mul(k, p, xy) == 0 {
        return 0;
    }
    let i = 0;
    while i < 32 fuel 32 {
        mem_st8(out, 32, i, ei_xy[i]);
        i = i + 1;
    }
    return 1;
}

// ei_k[0..16] = kE, ei_k[16..32] = kM, ei_mk = SHA256(kM) from ei_z.
fn ei_kdf() -> u64 {
    ei_xy[0] = 0;
    ei_xy[1] = 0;
    ei_xy[2] = 0;
    ei_xy[3] = 1;
    let i = 0;
    while i < 32 fuel 32 {
        ei_xy[4 + i] = ei_z[i];
        i = i + 1;
    }
    sha256_to(bufaddr(ei_xy), 36, bufaddr(ei_k));
    i = 0;
    while i < 16 fuel 16 {
        ei_km[i] = ei_k[16 + i];
        i = i + 1;
    }
    sha256_to(bufaddr(ei_km), 16, bufaddr(ei_mk));
    return 0;
}

// ln bytes from (s, sn) to (d, dn); halts unless ln fits both spans (the
// callers size them so), so the loop's k < dn and k < sn never end it early.
@span(d, dn, s, sn) fn ei_cp(d: u64, dn: u64, s: u64, sn: u64, ln: u64) -> u64 {
    if ln > dn || ln > sn || ln > EI_MAX {
        rt_fatal(70);
        return 0;
    }
    let k = 0;
    while k < ln && k < dn && k < sn fuel 1099511627776 {
        mem_st8(d, dn, k, mem_ld8(s, sn, k) & 255);
        k = k + 1;
    }
    return 0;
}

// out maps on >= n + EI_OVER bytes: 0x04, the ephemeral key, the IV, the
// ciphertext, the tag; 0, as for a bad key, if it is shorter.
@span(msg, n, s2, s2n, rnd, 48, out, on) fn ei_encrypt(p: u64, msg: u64, n: u64, s2: u64, s2n: u64, rnd: u64, out: u64, on: u64) -> u64 {
    if n > EI_MAX {
        // the old copy loop ran out of fuel (trapped): nothing encrypted
        return 0;
    }
    let need = n + EI_OVER;
    if need > on {
        return 0;
    }
    return ei_encrypt_s(p, msg, n, s2, s2n, rnd, out, need);
}

@span(msg, n, s2, s2n, rnd, 48, out, on) fn ei_encrypt_s(p: u64, msg: u64, n: u64, s2: u64, s2n: u64, rnd: u64, out: u64, on: u64) -> u64 {
    if on < EI_OVER || n > on - EI_OVER {
        // ei_encrypt passes n + EI_OVER: nothing encrypted
        return 0;
    }
    mem_st8(out, on, 0, 4);
    if ei_pub(rnd, mem_at(out, on, 1)) == 0 {
        return 0;
    }
    if ei_ecdh(rnd, p, ei_z) == 0 {
        return 0;
    }
    ei_kdf();
    let iv = rnd + 32;
    ei_cp(out + 65, on - 65, rnd + 32, 48 - 32, 16);
    let co = mem_at(out, on, 81);
    ei_cp(out + 81, on - 81, msg, n, n);
    let cx = ei_ctx(iv);
    // ct-declassify: the ciphertext goes on the wire
    ei_ctr(cx, co, n);
    // the MAC covers iv || c: 16 + n of the on - 65 bytes at out + 65
    let oa = 65;
    let ivr = on - oa;
    let ivn = 16 + n;
    if ivn > ivr {
        return 0;
    }
    ei_mac(out + oa, ivn, s2, s2n);
    let tp = 81 + n;
    if tp > on {
        return 0;
    }
    // ct-declassify: the tag goes on the wire
    ei_cp(out + tp, on - tp, ei_tag, 32, 32);
    return on;
}

// in maps n bytes; out maps on >= n - EI_OVER bytes (the plaintext);
// U64_ALL, as for a bad tag, if it is shorter.
@span(in, n, s2, s2n, out, on) fn ei_decrypt(k: u64, in: u64, n: u64, s2: u64, s2n: u64, out: u64, on: u64) -> u64 {
    if n < EI_OVER {
        return U64_ALL;
    }
    let m = n - EI_OVER;
    if m > on {
        // the plaintext does not fit out: refused
        return U64_ALL;
    }
    return ei_decrypt_s(k, in, n, s2, s2n, out, m);
}

// 0 when the 32 bytes at t equal ei_tag.
@span(t, tn) fn ei_tagdiff(t: u64, tn: u64) -> u64 {
    if tn < 32 {
        // no room for a tag: a mismatch
        return 1;
    }
    let d = 0;
    let i = 0;
    while i < 32 fuel 32 {
        d = d | (ei_tag[i] ^ mem_ld8(t, tn, i));
        i = i + 1;
    }
    // ct-declassify: only its zero test is used (the tag check's verdict)
    return d;
}

@span(in, n, s2, s2n, out, m) fn ei_decrypt_s(k: u64, in: u64, n: u64, s2: u64, s2n: u64, out: u64, m: u64) -> u64 {
    if n < EI_OVER || m > n - EI_OVER {
        // ei_decrypt passes n - EI_OVER: refused if not
        return U64_ALL;
    }
    if mem_ld8(in, n, 0) != 4 {
        return U64_ALL;
    }
    if ei_ecdh(k, mem_at(in, n, 1), ei_z) == 0 {
        return U64_ALL;
    }
    ei_kdf();
    // the MAC covers iv || c: 16 + m of the n - 65 bytes at in + 65
    let ivi = in + 65;
    let ia = 65;
    let ivr = n - ia;
    let ivn = 16 + m;
    if ivn > ivr {
        return U64_ALL;
    }
    ei_mac(in + ia, ivn, s2, s2n);
    let tp = 81 + m;
    if tp > n {
        return U64_ALL;
    }
    if ei_tagdiff(in + tp, n - tp) != 0 {
        return U64_ALL;
    }
    if m > EI_MAX {
        // the old copy loop ran out of fuel (trapped): refused
        return U64_ALL;
    }
    ei_cp(out, m, in + 81, n - 81, m);
    let cx = ei_ctx(ivi);
    // ct-declassify: the plaintext is the peer's auth or ack message (its
    // nonce and keys go public in the handshake)
    ei_ctr(cx, out, m);
    return m;
}

@deterministic;

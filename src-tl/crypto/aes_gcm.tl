// AES-GCM (NIST SP 800-38D) in tl0 over crypto/aes.tl: 96-bit nonces,
// 16-byte tags, AES-128 or AES-256 keys. Matches RustCrypto aes-gcm 0.10.3
// (Aes128Gcm / Aes256Gcm): J0 = nonce || 0^31 || 1, a 32-bit big-endian
// counter from J0 + 1, tag = E_K(J0) ^ GHASH_H(A, C); decryption checks the
// tag (constant time) before decrypting anything, and refuses C longer than
// 2^36 + 16 bytes or A longer than 2^36 bytes like the crate does.
//
// Build: crypto/aes.tl crypto/aes_gcm.tl YOURS.tl.
// API (arena addresses; key and data secret, lengths and nonce public):
//   ag_seal(key, kn, nonce, aad, aad_n, pt, n, out, tag) -> 0
//       out[0..n] = ciphertext (out may equal pt), tag[0..16]; returns 1
//       (nothing written) for a bad key length or n > 2^36, aad_n > 2^36
//   ag_open(key, kn, nonce, aad, aad_n, ct, n, tag, out) -> 1 / 0
//       1: out[0..n] = plaintext (out may equal ct). 0: bad tag, bad key
//       length or a length over the limits; out is not written.
// GHASH multiplies bit by bit with masks (SP 800-38D Algorithm 1), so it has
// no tables and no secret-dependent branches.

const AG_HI = 0xe100000000000000;
const AG_CMAX = 68719476752;
const AG_AMAX = 68719476736;

var ag_h: [u64; 2];
var ag_x: [u64; 2];
var ag_pad: [u8; 16];
var ag_ctr: [u8; 64];
var ag_ks: [u8; 64];
var ag_s: [u8; 16];
var ag_j0: [u8; 16];

// ag_x = ag_x * ag_h in GF(2^128) (GCM bit order).
fn ct_ag_mul() -> u64 {
    let zh = 0;
    let zl = 0;
    let vh = ag_h[0];
    let vl = ag_h[1];
    let w = 0;
    while w < 2 fuel 2 {
        let x = ag_x[w];
        let i = 0;
        while i < 64 fuel 64 {
            let m = wsub(0, (x >> (63 - i)) & 1);
            zh = zh ^ (vh & m);
            zl = zl ^ (vl & m);
            let r = wsub(0, vl & 1);
            vl = (vl >> 1) | (vh << 63);
            vh = (vh >> 1) ^ (AG_HI & r);
            i = i + 1;
        }
        w = w + 1;
    }
    ag_x[0] = zh;
    ag_x[1] = zl;
    return 0;
}

// Big-endian u64 of ag_pad[o..o+8].
// ct-public: o
@pre(o <= 8) fn ct_ag_be64(o: u64) -> u64 {
    let v = 0;
    let i = 0;
    while i < 8 fuel 8 {
        v = (v << 8) | ag_pad[o + i];
        i = i + 1;
    }
    return v;
}

// X = (X ^ ag_pad) * H.
fn ct_ag_absorb() -> u64 {
    let hi = 0;
    let lo = 0;
    let b = 0;
    while b < 8 fuel 8 {
        hi = (hi << 8) | ag_pad[b];
        lo = (lo << 8) | ag_pad[8 + b];
        b = b + 1;
    }
    ag_x[0] = ag_x[0] ^ hi;
    ag_x[1] = ag_x[1] ^ lo;
    ct_ag_mul();
    return 0;
}

// GHASH update_padded over n bytes at a: each 16-byte block, the last
// zero padded, into ag_pad and absorbed.
@span(a, n) @pre(n <= AG_CMAX)
fn ag_feed(a: u64, n: u64) -> u64 {
    let nb = (n + 15) / 16;
    let blk = 0;
    while blk < nb fuel 4294967297 {
        let off = 16 * blk;
        let j = 0;
        while j < 16 fuel 16 {
            let v = 0;
            let q = off + j;
            if q < n {
                v = load8(a + q);
            }
            ag_pad[j] = v;
            j = j + 1;
        }
        ct_ag_absorb();
        blk = blk + 1;
    }
    return 0;
}

// H = E_K(0), X = 0, J0 = nonce || 0 0 0 1, S = E_K(J0).
@span(nonce, 12)
fn ag_begin(nonce: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        ag_pad[i] = 0;
        i = i + 1;
    }
    aes_encrypt_block(ag_pad, ag_pad);
    ag_h[0] = ct_ag_be64(0);
    ag_h[1] = ct_ag_be64(8);
    ag_x[0] = 0;
    ag_x[1] = 0;
    let j = 0;
    while j < 12 fuel 12 {
        ag_j0[j] = load8(nonce + j);
        j = j + 1;
    }
    ag_j0[12] = 0;
    ag_j0[13] = 0;
    ag_j0[14] = 0;
    ag_j0[15] = 1;
    aes_encrypt_block(ag_j0, ag_s);
    return 0;
}

// The length block, then S ^= GHASH (the full tag in ag_s).
@pre(aad_n <= AG_CMAX && n <= AG_CMAX)
fn ag_finish(aad_n: u64, n: u64) -> u64 {
    ag_x[0] = ag_x[0] ^ (aad_n * 8);
    ag_x[1] = ag_x[1] ^ (n * 8);
    ct_ag_mul();
    ct_ag_tagx();
    return 0;
}

fn ct_ag_tagx() -> u64 {
    let i = 0;
    while i < 8 fuel 8 {
        ag_s[i] = ag_s[i] ^ ((ag_x[0] >> (56 - 8 * i)) & 255);
        ag_s[8 + i] = ag_s[8 + i] ^ ((ag_x[1] >> (56 - 8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// Ctr32BE keystream over n bytes from src to dst, the first counter block
// J0 + 1 (the counter wraps mod 2^32 like the crate's): block blk's four
// counters from 2 + 4 blk.
@span(src, n, dst, n) @pre(n <= AG_CMAX)
fn ag_ctr_apply(src: u64, dst: u64, n: u64) -> u64 {
    let nb = (n + 63) / 64;
    let blk = 0;
    while blk < nb fuel 1073741825 {
        let c = (2 + 4 * blk) & 4294967295;
        let b = 0;
        while b < 4 fuel 4 {
            let j = 0;
            while j < 12 fuel 12 {
                ag_ctr[16 * b + j] = ag_j0[j];
                j = j + 1;
            }
            let v = (c + b) & 4294967295;
            ag_ctr[16 * b + 12] = (v >> 24) & 255;
            ag_ctr[16 * b + 13] = (v >> 16) & 255;
            ag_ctr[16 * b + 14] = (v >> 8) & 255;
            ag_ctr[16 * b + 15] = v & 255;
            b = b + 1;
        }
        aes_encrypt4(ag_ctr, ag_ks);
        let off = 64 * blk;
        let i = 0;
        while i < 64 fuel 64 {
            let q = off + i;
            if q < n {
                store8(dst + q, load8(src + q) ^ ag_ks[i]);
            }
            i = i + 1;
        }
        blk = blk + 1;
    }
    return 0;
}

@span(key, kn, nonce, 12, aad, aad_n, pt, n, out, n, tag, 16)
fn ag_seal(key: u64, kn: u64, nonce: u64, aad: u64, aad_n: u64, pt: u64, n: u64, out: u64, tag: u64) -> u64 {
    if n > AG_AMAX || aad_n > AG_AMAX {
        return 1;
    }
    if aes_set_key(key, kn) != 0 {
        return 1;
    }
    ag_begin(nonce);
    ag_ctr_apply(pt, out, n);
    ag_feed(aad, aad_n);
    ag_feed(out, n);
    ag_finish(aad_n, n);
    let i = 0;
    while i < 16 fuel 16 {
        store8(tag + i, ag_s[i]);
        i = i + 1;
    }
    return 0;
}

// 1 when ag_s equals the 16 bytes at tag.
// ct-public: tag
@span(tag, 16)
fn ct_ag_tag_eq(tag: u64) -> u64 {
    let d = 0;
    let i = 0;
    while i < 16 fuel 16 {
        d = d | (ag_s[i] ^ load8(tag + i));
        i = i + 1;
    }
    return (wsub(d, 1) >> 63) & 1;
}

@span(key, kn, nonce, 12, aad, aad_n, ct, n, tag, 16, out, n)
fn ag_open(key: u64, kn: u64, nonce: u64, aad: u64, aad_n: u64, ct: u64, n: u64, tag: u64, out: u64) -> u64 {
    if n > AG_CMAX || aad_n > AG_AMAX {
        return 0;
    }
    if aes_set_key(key, kn) != 0 {
        return 0;
    }
    ag_begin(nonce);
    ag_feed(aad, aad_n);
    ag_feed(ct, n);
    ag_finish(aad_n, n);
    if ct_ag_tag_eq(tag) != 1 {
        return 0;
    }
    ag_ctr_apply(ct, out, n);
    return 1;
}

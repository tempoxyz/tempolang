// ChaCha20-Poly1305 AEAD (RFC 8439, IETF 96-bit nonce, 32-bit block
// counter) in tl0: the record cipher of commonware-stream's encrypted
// transport (commonware-cryptography ChaCha20Poly1305: one key per direction,
// a 96-bit little-endian message counter as the nonce, 16-byte tags).
//
// Build: crypto/chacha20poly1305.tl YOURS.tl (needs nothing else).
// API (arena addresses; lengths public, keys and data secret):
//   cp_seal(key, nonce, aad, aad_n, pt, n, out) -> n + 16
//       out[0..n] = ciphertext, out[n..n+16] = tag; out may equal pt.
//   cp_open(key, nonce, aad, aad_n, ct, n, out) -> n - 16, or CP_FAIL
//       n counts the tag; on a bad tag (or n < 16) nothing is decrypted
//       and out[0..n-16] is zeroed. The tag compare is constant time.
//   cp_chacha20(key, nonce, counter, src, n, dst)  RFC 8439 2.4 stream
//   cp_block(key, nonce, counter, dst)             one 64-byte block
//   cp_poly1305(key, msg, n, dst)                  RFC 8439 2.5 MAC
// Words are u64 holding 32-bit values (additions masked to 32 bits);
// Poly1305 runs on five 26-bit limbs (no 64x64 multiply needed: products
// stay below 2^60). Every ct_ function passes ctlint: no branches, loop
// counters bounded by public values, only public indices and addresses.

const CP_M32 = 4294967295;
const CP_M26 = 67108863;
const CP_FAIL = 18446744073709551615;

var cp_in: [u64; 16];
var cp_x: [u64; 16];
var cp_ks: [u8; 64];
var cp_r: [u64; 5];
var cp_h: [u64; 5];
var cp_pads: [u64; 4];
var cp_pb: [u8; 17];
var cp_tag: [u8; 16];
var cp_otk: [u8; 32];

// ChaCha20 state from key (32 bytes), counter and nonce (12 bytes).
// ct-public: key nonce ctr
fn ct_cp_setup(key: u64, nonce: u64, ctr: u64) -> u64 {
    cp_in[0] = 0x61707865;
    cp_in[1] = 0x3320646e;
    cp_in[2] = 0x79622d32;
    cp_in[3] = 0x6b206574;
    let i = 0;
    while i < 8 fuel 8 {
        let a = key + 4 * i;
        cp_in[4 + i] = load8(a) | (load8(a + 1) << 8) | (load8(a + 2) << 16) | (load8(a + 3) << 24);
        i = i + 1;
    }
    cp_in[12] = ctr & CP_M32;
    let j = 0;
    while j < 3 fuel 3 {
        let b = nonce + 4 * j;
        cp_in[13 + j] = load8(b) | (load8(b + 1) << 8) | (load8(b + 2) << 16) | (load8(b + 3) << 24);
        j = j + 1;
    }
    return 0;
}

// 32-bit x rotated left by n, 1 <= n <= 31.
// ct-public: n
fn ct_cp_rotl(x: u64, n: u64) -> u64 {
    return ((x << n) | (x >> (32 - n))) & CP_M32;
}

// ct-public: a b c d
fn ct_cp_qr(a: u64, b: u64, c: u64, d: u64) -> u64 {
    let xa = cp_x[a];
    let xb = cp_x[b];
    let xc = cp_x[c];
    let xd = cp_x[d];
    xa = (xa + xb) & CP_M32;
    xd = ct_cp_rotl(xd ^ xa, 16);
    xc = (xc + xd) & CP_M32;
    xb = ct_cp_rotl(xb ^ xc, 12);
    xa = (xa + xb) & CP_M32;
    xd = ct_cp_rotl(xd ^ xa, 8);
    xc = (xc + xd) & CP_M32;
    xb = ct_cp_rotl(xb ^ xc, 7);
    cp_x[a] = xa;
    cp_x[b] = xb;
    cp_x[c] = xc;
    cp_x[d] = xd;
    return 0;
}

// The block of cp_in (20 rounds) into cp_ks as 64 bytes.
fn ct_cp_core() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        cp_x[i] = cp_in[i];
        i = i + 1;
    }
    let r = 0;
    while r < 10 fuel 10 {
        ct_cp_qr(0, 4, 8, 12);
        ct_cp_qr(1, 5, 9, 13);
        ct_cp_qr(2, 6, 10, 14);
        ct_cp_qr(3, 7, 11, 15);
        ct_cp_qr(0, 5, 10, 15);
        ct_cp_qr(1, 6, 11, 12);
        ct_cp_qr(2, 7, 8, 13);
        ct_cp_qr(3, 4, 9, 14);
        r = r + 1;
    }
    let k = 0;
    while k < 16 fuel 16 {
        let v = (cp_x[k] + cp_in[k]) & CP_M32;
        cp_ks[4 * k] = v & 255;
        cp_ks[4 * k + 1] = (v >> 8) & 255;
        cp_ks[4 * k + 2] = (v >> 16) & 255;
        cp_ks[4 * k + 3] = v >> 24;
        k = k + 1;
    }
    return 0;
}

// dst[0..k] = src[0..k] ^ keystream, k <= 64.
// ct-public: src dst k
fn ct_cp_xor(src: u64, dst: u64, k: u64) -> u64 {
    let i = 0;
    while i < k fuel 64 {
        store8(dst + i, load8(src + i) ^ cp_ks[i]);
        i = i + 1;
    }
    return 0;
}

// ChaCha20 over n bytes from block counter ctr (state already set up).
// ct-entry
// ct-public: ctr src n dst
fn cp_stream(ctr: u64, src: u64, n: u64, dst: u64) -> u64 {
    let p = 0;
    let c = ctr;
    while p < n fuel 1099511627776 {
        cp_in[12] = c & CP_M32;
        ct_cp_core();
        let k = 64;
        if n - p < k {
            k = n - p;
        }
        ct_cp_xor(src + p, dst + p, k);
        p = p + k;
        c = c + 1;
    }
    return 0;
}

fn cp_chacha20(key: u64, nonce: u64, ctr: u64, src: u64, n: u64, dst: u64) -> u64 {
    ct_cp_setup(key, nonce, ctr);
    return cp_stream(ctr, src, n, dst);
}

// ct-public: dst
fn ct_cp_ksout(dst: u64) -> u64 {
    let i = 0;
    while i < 64 fuel 64 {
        store8(dst + i, cp_ks[i]);
        i = i + 1;
    }
    return 0;
}

fn cp_block(key: u64, nonce: u64, ctr: u64, dst: u64) -> u64 {
    ct_cp_setup(key, nonce, ctr);
    ct_cp_core();
    return ct_cp_ksout(dst);
}

// Little-endian 32-bit word at a.
// ct-public: a
fn ct_cp_le32(a: u64) -> u64 {
    return load8(a) | (load8(a + 1) << 8) | (load8(a + 2) << 16) | (load8(a + 3) << 24);
}

// Poly1305 key (r clamped into 26-bit limbs, s) from the 32 bytes at key.
// ct-public: key
fn ct_cp_poly_init(key: u64) -> u64 {
    let t0 = ct_cp_le32(key);
    let t1 = ct_cp_le32(key + 4);
    let t2 = ct_cp_le32(key + 8);
    let t3 = ct_cp_le32(key + 12);
    cp_r[0] = t0 & 0x3ffffff;
    cp_r[1] = ((t0 >> 26) | (t1 << 6)) & 0x3ffff03;
    cp_r[2] = ((t1 >> 20) | (t2 << 12)) & 0x3ffc0ff;
    cp_r[3] = ((t2 >> 14) | (t3 << 18)) & 0x3f03fff;
    cp_r[4] = (t3 >> 8) & 0x00fffff;
    let i = 0;
    while i < 5 fuel 5 {
        cp_h[i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < 4 fuel 4 {
        cp_pads[j] = ct_cp_le32(key + 16 + 4 * j);
        j = j + 1;
    }
    return 0;
}

// cp_pb[0..17] = 0, then the k <= 16 bytes at a.
// ct-public: a k
fn ct_cp_pb_load(a: u64, k: u64) -> u64 {
    let i = 0;
    while i < 17 fuel 17 {
        cp_pb[i] = 0;
        i = i + 1;
    }
    let j = 0;
    while j < k fuel 16 {
        cp_pb[j] = load8(a + j);
        j = j + 1;
    }
    return 0;
}

// h = (h + block) * r mod 2^130 - 5 for the 16 bytes in cp_pb; hibit is 1
// for a full block (2^128 added), 0 for a padded final one.
// ct-public: hibit
fn ct_cp_poly_block(hibit: u64) -> u64 {
    let t0 = cp_pb[0] | (cp_pb[1] << 8) | (cp_pb[2] << 16) | (cp_pb[3] << 24);
    let t1 = cp_pb[4] | (cp_pb[5] << 8) | (cp_pb[6] << 16) | (cp_pb[7] << 24);
    let t2 = cp_pb[8] | (cp_pb[9] << 8) | (cp_pb[10] << 16) | (cp_pb[11] << 24);
    let t3 = cp_pb[12] | (cp_pb[13] << 8) | (cp_pb[14] << 16) | (cp_pb[15] << 24);
    let h0 = cp_h[0] + (t0 & CP_M26);
    let h1 = cp_h[1] + (((t0 >> 26) | (t1 << 6)) & CP_M26);
    let h2 = cp_h[2] + (((t1 >> 20) | (t2 << 12)) & CP_M26);
    let h3 = cp_h[3] + (((t2 >> 14) | (t3 << 18)) & CP_M26);
    let h4 = cp_h[4] + ((t3 >> 8) | (hibit << 24));
    let r0 = cp_r[0];
    let r1 = cp_r[1];
    let r2 = cp_r[2];
    let r3 = cp_r[3];
    let r4 = cp_r[4];
    let s1 = r1 * 5;
    let s2 = r2 * 5;
    let s3 = r3 * 5;
    let s4 = r4 * 5;
    let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
    let d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2;
    let d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3;
    let d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4;
    let d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0;
    let c = d0 >> 26;
    h0 = d0 & CP_M26;
    d1 = d1 + c;
    c = d1 >> 26;
    h1 = d1 & CP_M26;
    d2 = d2 + c;
    c = d2 >> 26;
    h2 = d2 & CP_M26;
    d3 = d3 + c;
    c = d3 >> 26;
    h3 = d3 & CP_M26;
    d4 = d4 + c;
    c = d4 >> 26;
    h4 = d4 & CP_M26;
    h0 = h0 + c * 5;
    c = h0 >> 26;
    h0 = h0 & CP_M26;
    h1 = h1 + c;
    cp_h[0] = h0;
    cp_h[1] = h1;
    cp_h[2] = h2;
    cp_h[3] = h3;
    cp_h[4] = h4;
    return 0;
}

// Feed n bytes at a: full blocks, then (pad = 1) an RFC 8439 2.5 final
// partial block with its 0x01 byte, or (pad = 0) a zero-padded full block
// as the AEAD's pad16 needs.
// ct-entry
// ct-public: a n pad
fn cp_poly_feed(a: u64, n: u64, pad: u64) -> u64 {
    let p = 0;
    while n - p >= 16 fuel 1099511627776 {
        ct_cp_pb_load(a + p, 16);
        ct_cp_poly_block(1);
        p = p + 16;
    }
    if p < n {
        ct_cp_pb_load(a + p, n - p);
        if pad == 1 {
            cp_pb[n - p] = 1;
            ct_cp_poly_block(0);
        } else {
            ct_cp_poly_block(1);
        }
    }
    return 0;
}

// Tag = (h mod 2^130 - 5) + s mod 2^128 into cp_tag.
fn ct_cp_poly_finish() -> u64 {
    let h0 = cp_h[0];
    let h1 = cp_h[1];
    let h2 = cp_h[2];
    let h3 = cp_h[3];
    let h4 = cp_h[4];
    let c = h1 >> 26;
    h1 = h1 & CP_M26;
    h2 = h2 + c;
    c = h2 >> 26;
    h2 = h2 & CP_M26;
    h3 = h3 + c;
    c = h3 >> 26;
    h3 = h3 & CP_M26;
    h4 = h4 + c;
    c = h4 >> 26;
    h4 = h4 & CP_M26;
    h0 = h0 + c * 5;
    c = h0 >> 26;
    h0 = h0 & CP_M26;
    h1 = h1 + c;
    // g = h + 5 - 2^130; take g when it is non-negative (h >= p).
    let g0 = h0 + 5;
    c = g0 >> 26;
    g0 = g0 & CP_M26;
    let g1 = h1 + c;
    c = g1 >> 26;
    g1 = g1 & CP_M26;
    let g2 = h2 + c;
    c = g2 >> 26;
    g2 = g2 & CP_M26;
    let g3 = h3 + c;
    c = g3 >> 26;
    g3 = g3 & CP_M26;
    let g4 = wsub(h4 + c, 67108864);
    let neg = g4 >> 63;
    let mg = wsub(neg, 1);
    let mh = wsub(0, neg);
    h0 = (h0 & mh) | (g0 & mg);
    h1 = (h1 & mh) | (g1 & mg);
    h2 = (h2 & mh) | (g2 & mg);
    h3 = (h3 & mh) | (g3 & mg);
    h4 = (h4 & mh) | (g4 & CP_M26 & mg);
    let w0 = (h0 | (h1 << 26)) & CP_M32;
    let w1 = ((h1 >> 6) | (h2 << 20)) & CP_M32;
    let w2 = ((h2 >> 12) | (h3 << 14)) & CP_M32;
    let w3 = ((h3 >> 18) | (h4 << 8)) & CP_M32;
    let f = w0 + cp_pads[0];
    w0 = f & CP_M32;
    f = w1 + cp_pads[1] + (f >> 32);
    w1 = f & CP_M32;
    f = w2 + cp_pads[2] + (f >> 32);
    w2 = f & CP_M32;
    f = w3 + cp_pads[3] + (f >> 32);
    w3 = f & CP_M32;
    let k = 0;
    while k < 4 fuel 4 {
        cp_tag[k] = (w0 >> (8 * k)) & 255;
        cp_tag[4 + k] = (w1 >> (8 * k)) & 255;
        cp_tag[8 + k] = (w2 >> (8 * k)) & 255;
        cp_tag[12 + k] = (w3 >> (8 * k)) & 255;
        k = k + 1;
    }
    return 0;
}

// ct-public: dst
fn ct_cp_tagout(dst: u64) -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        store8(dst + i, cp_tag[i]);
        i = i + 1;
    }
    return 0;
}

fn cp_poly1305(key: u64, msg: u64, n: u64, dst: u64) -> u64 {
    ct_cp_poly_init(key);
    cp_poly_feed(msg, n, 1);
    ct_cp_poly_finish();
    return ct_cp_tagout(dst);
}

// The one-time Poly1305 key: block 0's first 32 bytes, into cp_otk.
fn ct_cp_otk() -> u64 {
    cp_in[12] = 0;
    ct_cp_core();
    let i = 0;
    while i < 32 fuel 32 {
        cp_otk[i] = cp_ks[i];
        i = i + 1;
    }
    return 0;
}

// The AEAD tag over aad and ciphertext ct (n bytes) into cp_tag.
// ct-entry
// ct-public: aad aad_n ct n
fn cp_aead_tag(aad: u64, aad_n: u64, ct: u64, n: u64) -> u64 {
    ct_cp_poly_init(bufaddr(cp_otk));
    cp_poly_feed(aad, aad_n, 0);
    cp_poly_feed(ct, n, 0);
    let k = 0;
    while k < 8 fuel 8 {
        cp_pb[k] = (aad_n >> (8 * k)) & 255;
        cp_pb[8 + k] = (n >> (8 * k)) & 255;
        k = k + 1;
    }
    ct_cp_poly_block(1);
    return ct_cp_poly_finish();
}

// ct-entry
// ct-public: key nonce aad aad_n pt n out
fn cp_seal(key: u64, nonce: u64, aad: u64, aad_n: u64, pt: u64, n: u64, out: u64) -> u64 {
    ct_cp_setup(key, nonce, 0);
    ct_cp_otk();
    cp_stream(1, pt, n, out);
    cp_aead_tag(aad, aad_n, out, n);
    ct_cp_tagout(out + n);
    return n + 16;
}

// 1 when the 16 bytes at a equal cp_tag, else 0, in constant time.
// ct-public: a
fn ct_cp_tag_eq(a: u64) -> u64 {
    let acc = 0;
    let i = 0;
    while i < 16 fuel 16 {
        acc = acc | (load8(a + i) ^ cp_tag[i]);
        i = i + 1;
    }
    return wsub(acc, 1) >> 63;
}

// ct-public: dst n
fn ct_cp_zero(dst: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        store8(dst + i, 0);
        i = i + 1;
    }
    return 0;
}

// ct-entry
// ct-public: key nonce aad aad_n ct n out
fn cp_open(key: u64, nonce: u64, aad: u64, aad_n: u64, ct: u64, n: u64, out: u64) -> u64 {
    if n < 16 {
        return CP_FAIL;
    }
    let m = n - 16;
    ct_cp_setup(key, nonce, 0);
    ct_cp_otk();
    cp_aead_tag(aad, aad_n, ct, m);
    // ct-declassify: the tag check's verdict is the result
    let ok = ct_cp_tag_eq(ct + m);
    if ok != 1 {
        ct_cp_zero(out, m);
        return CP_FAIL;
    }
    cp_stream(1, ct, m, out);
    return m;
}
@legacy;

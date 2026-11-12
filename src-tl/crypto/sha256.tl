// SHA-256 (FIPS 180-4) in tl0: for P256/WebAuthn transaction signatures,
// the 0x02 precompile and BLS hash_to_G1 (expand_message_xmd).
//
// Build: crypto/sha256.tl YOURS.tl (needs nothing else).
// API (lengths public, data may be secret):
//   sha256_mem(addr, len)       hash len bytes at an arena address; the
//                               digest lands in s2out[0..32] (bytes)
//   sha256_to(src, n, dst)      same, then stores the 32 digest bytes at
//                               arena address dst; returns 0
//   Streaming over pieces: sha256_init(); sha256_update(addr, len) any
//   number of times; sha256_final() (digest in s2out).
// Words are u64 holding 32-bit values; additions are masked to 32 bits.
// ct_sha256_block has no branches and only loop-counter indices.

const S2_M32 = 4294967295;

var s2k: [u64; 64];
var s2h: [u64; 8];
var s2w: [u64; 64];
var s2blk: [u8; 64];
var s2out: [u8; 32];
var s2_fill: u64;
var s2_total: u64;
var s2_ready: u64;

fn sha256_consts() -> u64 {
    s2k[0] = 0x428a2f98; s2k[1] = 0x71374491; s2k[2] = 0xb5c0fbcf; s2k[3] = 0xe9b5dba5;
    s2k[4] = 0x3956c25b; s2k[5] = 0x59f111f1; s2k[6] = 0x923f82a4; s2k[7] = 0xab1c5ed5;
    s2k[8] = 0xd807aa98; s2k[9] = 0x12835b01; s2k[10] = 0x243185be; s2k[11] = 0x550c7dc3;
    s2k[12] = 0x72be5d74; s2k[13] = 0x80deb1fe; s2k[14] = 0x9bdc06a7; s2k[15] = 0xc19bf174;
    s2k[16] = 0xe49b69c1; s2k[17] = 0xefbe4786; s2k[18] = 0x0fc19dc6; s2k[19] = 0x240ca1cc;
    s2k[20] = 0x2de92c6f; s2k[21] = 0x4a7484aa; s2k[22] = 0x5cb0a9dc; s2k[23] = 0x76f988da;
    s2k[24] = 0x983e5152; s2k[25] = 0xa831c66d; s2k[26] = 0xb00327c8; s2k[27] = 0xbf597fc7;
    s2k[28] = 0xc6e00bf3; s2k[29] = 0xd5a79147; s2k[30] = 0x06ca6351; s2k[31] = 0x14292967;
    s2k[32] = 0x27b70a85; s2k[33] = 0x2e1b2138; s2k[34] = 0x4d2c6dfc; s2k[35] = 0x53380d13;
    s2k[36] = 0x650a7354; s2k[37] = 0x766a0abb; s2k[38] = 0x81c2c92e; s2k[39] = 0x92722c85;
    s2k[40] = 0xa2bfe8a1; s2k[41] = 0xa81a664b; s2k[42] = 0xc24b8b70; s2k[43] = 0xc76c51a3;
    s2k[44] = 0xd192e819; s2k[45] = 0xd6990624; s2k[46] = 0xf40e3585; s2k[47] = 0x106aa070;
    s2k[48] = 0x19a4c116; s2k[49] = 0x1e376c08; s2k[50] = 0x2748774c; s2k[51] = 0x34b0bcb5;
    s2k[52] = 0x391c0cb3; s2k[53] = 0x4ed8aa4a; s2k[54] = 0x5b9cca4f; s2k[55] = 0x682e6ff3;
    s2k[56] = 0x748f82ee; s2k[57] = 0x78a5636f; s2k[58] = 0x84c87814; s2k[59] = 0x8cc70208;
    s2k[60] = 0x90befffa; s2k[61] = 0xa4506ceb; s2k[62] = 0xbef9a3f7; s2k[63] = 0xc67178f2;
    s2_ready = 1;
    return 0;
}

// 32-bit x rotated right by n, 1 <= n <= 31.
fn ct_rotr32(x: u64, n: u64) -> u64 {
    return ((x >> n) | (x << (32 - n))) & S2_M32;
}

// One compression of s2blk into s2h.
fn ct_sha256_block() -> u64 {
    let t = 0;
    while t < 16 fuel 16 {
        s2w[t] = (s2blk[4 * t] << 24) | (s2blk[4 * t + 1] << 16) | (s2blk[4 * t + 2] << 8) | s2blk[4 * t + 3];
        t = t + 1;
    }
    while t < 64 fuel 48 {
        let x = s2w[t - 15];
        let y = s2w[t - 2];
        let s0 = ct_rotr32(x, 7) ^ ct_rotr32(x, 18) ^ (x >> 3);
        let s1 = ct_rotr32(y, 17) ^ ct_rotr32(y, 19) ^ (y >> 10);
        s2w[t] = (s2w[t - 16] + s0 + s2w[t - 7] + s1) & S2_M32;
        t = t + 1;
    }
    let a = s2h[0];
    let b = s2h[1];
    let c = s2h[2];
    let d = s2h[3];
    let e = s2h[4];
    let f = s2h[5];
    let g = s2h[6];
    let h = s2h[7];
    let i = 0;
    while i < 64 fuel 64 {
        let bs1 = ct_rotr32(e, 6) ^ ct_rotr32(e, 11) ^ ct_rotr32(e, 25);
        let ch = (e & f) ^ ((e ^ S2_M32) & g);
        let t1 = (h + bs1 + ch + s2k[i] + s2w[i]) & S2_M32;
        let bs0 = ct_rotr32(a, 2) ^ ct_rotr32(a, 13) ^ ct_rotr32(a, 22);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let t2 = (bs0 + maj) & S2_M32;
        h = g;
        g = f;
        f = e;
        e = (d + t1) & S2_M32;
        d = c;
        c = b;
        b = a;
        a = (t1 + t2) & S2_M32;
        i = i + 1;
    }
    s2h[0] = (s2h[0] + a) & S2_M32;
    s2h[1] = (s2h[1] + b) & S2_M32;
    s2h[2] = (s2h[2] + c) & S2_M32;
    s2h[3] = (s2h[3] + d) & S2_M32;
    s2h[4] = (s2h[4] + e) & S2_M32;
    s2h[5] = (s2h[5] + f) & S2_M32;
    s2h[6] = (s2h[6] + g) & S2_M32;
    s2h[7] = (s2h[7] + h) & S2_M32;
    return 0;
}

fn sha256_init() -> u64 {
    if s2_ready == 0 {
        sha256_consts();
    }
    s2h[0] = 0x6a09e667;
    s2h[1] = 0xbb67ae85;
    s2h[2] = 0x3c6ef372;
    s2h[3] = 0xa54ff53a;
    s2h[4] = 0x510e527f;
    s2h[5] = 0x9b05688c;
    s2h[6] = 0x1f83d9ab;
    s2h[7] = 0x5be0cd19;
    s2_fill = 0;
    s2_total = 0;
    return 0;
}

fn sha256_update(addr: u64, len: u64) -> u64 {
    let i = 0;
    while i < len fuel 1099511627776 {
        s2blk[s2_fill] = load8(addr + i);
        s2_fill = s2_fill + 1;
        if s2_fill == 64 {
            ct_sha256_block();
            s2_fill = 0;
        }
        i = i + 1;
    }
    s2_total = s2_total + len;
    return 0;
}

fn sha256_final() -> u64 {
    let bits = s2_total * 8;
    s2blk[s2_fill] = 0x80;
    s2_fill = s2_fill + 1;
    if s2_fill > 56 {
        while s2_fill < 64 fuel 64 {
            s2blk[s2_fill] = 0;
            s2_fill = s2_fill + 1;
        }
        ct_sha256_block();
        s2_fill = 0;
    }
    while s2_fill < 56 fuel 64 {
        s2blk[s2_fill] = 0;
        s2_fill = s2_fill + 1;
    }
    let k = 0;
    while k < 8 fuel 8 {
        s2blk[56 + k] = (bits >> (56 - 8 * k)) & 255;
        k = k + 1;
    }
    ct_sha256_block();
    let j = 0;
    while j < 8 fuel 8 {
        s2out[4 * j] = s2h[j] >> 24;
        s2out[4 * j + 1] = (s2h[j] >> 16) & 255;
        s2out[4 * j + 2] = (s2h[j] >> 8) & 255;
        s2out[4 * j + 3] = s2h[j] & 255;
        j = j + 1;
    }
    return 0;
}

fn sha256_mem(addr: u64, len: u64) -> u64 {
    sha256_init();
    sha256_update(addr, len);
    return sha256_final();
}

fn sha256_to(src: u64, n: u64, dst: u64) -> u64 {
    sha256_mem(src, n);
    let i = 0;
    while i < 32 fuel 32 {
        store8(dst + i, s2out[i]);
        i = i + 1;
    }
    return 0;
}

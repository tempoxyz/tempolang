// Glue between tl-exec and the crypto lane's hashes (src-tl/crypto/keccak.tl,
// keccak_f.tl). Build after them.
//   w_keccak(d, buf, off, n)   d = keccak256(buf[off..off+n]) as a WORD
// The digest of the last call is also in kout[0..32] (crypto/keccak.tl),
// except for a 64-byte input the memo below answered.
@deterministic;

// 64-byte inputs (KECCAK256 of a mapping slot: key, slot) go through a
// direct-mapped memo of WK_N entries, each the 64 input bytes and the
// digest as a WORD; an entry answers only when its 64 bytes equal the
// input, so a hit is the hash itself. Kept across transactions and blocks
// (the function is pure; a forked worker has its own copy).
const WK_N = 4096;
const WK_E = 96;
var wk_m: [u8; 393216];        // WK_N * WK_E
enum WkFill {
    Empty,
    Filled,
}
var wk_ok: [WkFill; 4096];

// The memo's entry for the 64 bytes at p.
@span(p, 64) fn wk_slot(p: u64) -> u64 {
    return wmul(load64(p) ^ load64(p + 24) ^ load64(p + 56), 11400714819323198485) >> 52;
}

// 1 with d the memo's digest of the 64 bytes at p, else 0.
@span(d, 32, p, 64) fn wk_get(d: u64, p: u64, h: u64) -> u64 {
    if h >= WK_N || wk_ok[h] != WkFill.Filled {
        return 0;
    }
    let e = bufaddr(wk_m) + h * WK_E;
    if veq(e, p, 64) {
        vcopy(d, e + 64, 32);
        return 1;
    }
    return 0;
}

@span(d, 32, p, 64) fn wk_put(d: u64, p: u64, h: u64) -> u64 {
    if h >= WK_N {
        return 0;
    }
    let e = bufaddr(wk_m) + h * WK_E;
    vcopy(e, p, 64);
    vcopy(e + 64, d, 32);
    wk_ok[h] = WkFill.Filled;
    return 0;
}

// kh, the digest of the last keccak256_mem, into the WORD at d.
@span(d, 32) fn wk_out(d: u64) -> u64 {
    let a = kh[0];
    let b = kh[1];
    let c = kh[2];
    store64(d, kh[3]);
    store64(d + 8, c);
    store64(d + 16, b);
    store64(d + 24, a);
    return 0;
}

// A 64-byte input through the memo: its digest into the WORD at d.
@span(d, 32, p, 64) fn wk_k64(d: u64, p: u64) -> u64 {
    let h = wk_slot(p);
    if wk_get(d, p, h) == 1 {
        return 0;
    }
    keccak256_mem(p, 64);
    wk_out(d);
    wk_put(d, p, h);
    return 0;
}

// w_keccak's 64-byte input, copied in from the caller's buffer, and the
// digest it copies out: wk_hash passes these globals to wk_k64 and wk_out,
// so their spans are proven and only the two copies are trusted.
var wk_in: [u8; 64];
var wk_dg: [u8; 32];

// The digest of the n bytes at p into wk_dg as a WORD; a 64-byte input is
// the copy in wk_in, through the memo.
@span(p, n) fn wk_hash(p: u64, n: u64) -> u64 {
    if n == 64 {
        return wk_k64(bufaddr(wk_dg), bufaddr(wk_in));
    }
    keccak256_mem(p, n);
    return wk_out(bufaddr(wk_dg));
}

@trusted("copies the 64 input bytes at buf + off into wk_in when n is 64, hands wk_hash buf + off as an n-byte span of the caller's buffer, and copies wk_hash's 32-byte digest from wk_dg into the WORD at d") fn w_keccak(d: u64, buf: u64, off: u64, n: u64) -> u64 {
    if n == 64 { vcopy(bufaddr(wk_in), buf + off, 64); }
    wk_hash(buf + off, n);
    vcopy(d, bufaddr(wk_dg), 32);
    return 0;
}
unitless w_keccak.off "a byte offset into buf; kept u64: seed/tlc inlines this small helper and binds a literal or const argument as an immediate only for a parameter spelled u64 (tl0c/gen.tl il_pu64), so a unit here changes the node ELF";
